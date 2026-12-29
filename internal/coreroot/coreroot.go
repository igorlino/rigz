// Package coreroot puts the files of the binary on disk, where bash can run
// them: one folder per version in the state directory. The folder is a copy
// that the user can write to, so every run compares it with the binary first.
package coreroot

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// file is one file of the binary.
type file struct {
	rel  string
	data []byte
	mode fs.FileMode
}

// RootDir is the folder of the unpacked copies, below the state folder.
const RootDir = "root"

// modeOf gives a file its mode. Embedding drops the modes, so the rule is the
// content: a file with a shebang line is executable, every other file is not.
// A test holds the repository to the same rule.
func modeOf(data []byte) fs.FileMode {
	if bytes.HasPrefix(data, []byte("#!")) {
		return 0o755
	}
	return 0o644
}

// read returns every file of the binary in order, and one digest of all of them.
func read(fsys fs.FS) ([]file, string, error) {
	var files []file
	err := fs.WalkDir(fsys, ".", func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		data, err := fs.ReadFile(fsys, path)
		if err != nil {
			return err
		}
		files = append(files, file{rel: path, data: data, mode: modeOf(data)})
		return nil
	})
	if err != nil {
		return nil, "", err
	}
	sort.Slice(files, func(i, j int) bool { return files[i].rel < files[j].rel })
	sum := sha256.New()
	for _, f := range files {
		fmt.Fprintf(sum, "%s\x00%d\x00", f.rel, len(f.data))
		sum.Write(f.data)
	}
	return files, hex.EncodeToString(sum.Sum(nil)), nil
}

// write puts one file on disk with its mode.
func write(path string, f file) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	// A plain write would keep the mode of a file that is there, and would
	// follow a link that somebody put in its place.
	if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return os.WriteFile(path, f.data, f.mode)
}

// Ensure returns the folder with the files of this binary, below stateDir.
// It unpacks them on the first run of a version and removes the folders of
// other versions. On a later run it compares every file with the binary: a
// file that differs is kept as a copy below stateDir/changed, restored and
// named in the notes. now names the folder of those copies.
func Ensure(fsys fs.FS, stateDir, version string, now time.Time) (root string, notes []string, err error) {
	files, digest, err := read(fsys)
	if err != nil {
		return "", nil, err
	}
	if len(files) == 0 {
		return "", nil, errors.New("the binary holds no module")
	}
	parent := filepath.Join(stateDir, RootDir)
	root = filepath.Join(parent, safeName(version)+"-"+digest[:12])

	if _, statErr := os.Stat(root); errors.Is(statErr, fs.ErrNotExist) {
		if err := unpack(files, parent, root); err != nil {
			return "", nil, err
		}
		removeOthers(parent, root)
		return root, nil, nil
	} else if statErr != nil {
		return "", nil, statErr
	}

	kept := filepath.Join(stateDir, "changed", now.UTC().Format("20060102T150405Z"))
	for _, f := range files {
		path := filepath.Join(root, filepath.FromSlash(f.rel))
		info, statErr := os.Lstat(path)
		switch {
		case errors.Is(statErr, fs.ErrNotExist):
			notes = append(notes, fmt.Sprintf("%s was missing and is restored", f.rel))
		case statErr != nil:
			return "", nil, statErr
		case !info.Mode().IsRegular():
			notes = append(notes, fmt.Sprintf("%s was not a plain file and is restored", f.rel))
		default:
			have, readErr := os.ReadFile(path)
			if readErr != nil {
				return "", nil, readErr
			}
			if bytes.Equal(have, f.data) {
				if info.Mode().Perm() != f.mode {
					if err := os.Chmod(path, f.mode); err != nil {
						return "", nil, err
					}
					notes = append(notes, fmt.Sprintf("%s had the mode %o and has %o again", f.rel, info.Mode().Perm(), f.mode))
				}
				continue
			}
			copyPath := filepath.Join(kept, filepath.FromSlash(f.rel))
			if err := os.MkdirAll(filepath.Dir(copyPath), 0o700); err != nil {
				return "", nil, err
			}
			if err := os.WriteFile(copyPath, have, 0o600); err != nil {
				return "", nil, err
			}
			notes = append(notes, fmt.Sprintf("%s was changed and is restored; the changed file is kept as %s", f.rel, copyPath))
		}
		if err := write(path, f); err != nil {
			return "", nil, err
		}
	}
	return root, notes, nil
}

// unpack writes the files to a folder of its own and then gives it its name in
// one step, so that a second rigz never sees half of a version.
func unpack(files []file, parent, root string) error {
	if err := os.MkdirAll(parent, 0o755); err != nil {
		return err
	}
	tmp, err := os.MkdirTemp(parent, ".unpack-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	for _, f := range files {
		if err := write(filepath.Join(tmp, filepath.FromSlash(f.rel)), f); err != nil {
			return err
		}
	}
	if err := os.Chmod(tmp, 0o755); err != nil {
		return err
	}
	if err := os.Rename(tmp, root); err != nil {
		// Another rigz unpacked the same version first: its folder is as good.
		if _, statErr := os.Stat(root); statErr == nil {
			return nil
		}
		return err
	}
	return nil
}

// removeOthers deletes the folders of other versions. A folder that another
// rigz is unpacking right now is left alone; one that was left behind long ago
// goes too.
func removeOthers(parent, root string) {
	entries, err := os.ReadDir(parent)
	if err != nil {
		return
	}
	for _, entry := range entries {
		path := filepath.Join(parent, entry.Name())
		if path == root {
			continue
		}
		if strings.HasPrefix(entry.Name(), ".unpack-") {
			if info, err := entry.Info(); err != nil || time.Since(info.ModTime()) < time.Hour {
				continue
			}
		}
		os.RemoveAll(path)
	}
}

// safeName makes a version usable as part of a folder name.
func safeName(version string) string {
	var b strings.Builder
	for _, r := range version {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '.', r == '-', r == '_', r == '+':
			b.WriteRune(r)
		default:
			b.WriteRune('_')
		}
	}
	if b.Len() == 0 {
		return "dev"
	}
	return b.String()
}
