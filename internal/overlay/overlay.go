// Package overlay keeps the list of the overlays of this machine: folders
// with modules that are not part of rigz, each approved by the person for one
// content (docs/design.md, "Layers and overlays", and docs/security.md, "Overlays").
package overlay

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"

	"github.com/igorlino/rigz/internal/datalist"
	"github.com/igorlino/rigz/internal/registry"
)

// Schema is the version of overlays.json.
const Schema = 1

// FileName is the list of the overlays, in the configuration folder; Dir is
// the folder that holds the copy of each one.
const (
	FileName = "overlays.json"
	Dir      = "overlays"
)

// Entry is one registered overlay.
type Entry struct {
	Name string `json:"name"`
	// Path is the folder that rigz reads: its copy below the configuration
	// folder, or the folder of the author for an overlay added with --dev.
	Path string `json:"path"`
	// Origin is where the content comes from: a folder, or a git address.
	Origin string `json:"origin"`
	// Git is true when the origin is a git address. Ref is the branch or tag
	// that "rigz overlay update" follows, and Commit the full hash that is in use.
	Git    bool   `json:"git,omitempty"`
	Ref    string `json:"ref,omitempty"`
	Commit string `json:"commit,omitempty"`
	// Dev marks an overlay that its author works on: no copy, no pin, no hash.
	Dev bool `json:"dev,omitempty"`
	// Hash is the sha256 of the approved content, and Quick that of the names,
	// sizes and times of its files, which every run compares.
	Hash  string `json:"hash,omitempty"`
	Quick string `json:"quick,omitempty"`
	// Approved is what the person saw and agreed to.
	Approved Summary `json:"approved"`
	Added    string  `json:"added,omitempty"`
}

// File is overlays.json.
type File struct {
	Schema   int     `json:"schema"`
	Overlays []Entry `json:"overlays"`
}

var namePattern = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)

// ValidName reports whether the name can be the name of an overlay. "core" is
// the source of the modules of rigz itself.
func ValidName(name string) bool {
	return namePattern.MatchString(name) && name != registry.CoreSource && len(name) <= 40
}

// Load reads the list. A machine without the file has no overlay.
func Load(cfgDir string) (File, error) {
	f := File{Schema: Schema}
	path := filepath.Join(cfgDir, FileName)
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return f, nil
	}
	if err != nil {
		return f, err
	}
	if err := json.Unmarshal(data, &f); err != nil {
		return f, fmt.Errorf("%s: %w", path, err)
	}
	if f.Schema != Schema {
		return f, fmt.Errorf("%s: schema %d, and this rigz reads %d", path, f.Schema, Schema)
	}
	seen := map[string]bool{}
	for _, o := range f.Overlays {
		if !ValidName(o.Name) || seen[o.Name] || !filepath.IsAbs(o.Path) {
			return f, fmt.Errorf("%s: the overlay %q needs a name of its own and an absolute path", path, o.Name)
		}
		seen[o.Name] = true
	}
	return f, nil
}

// Save writes the list in one step.
func Save(cfgDir string, f File) error {
	f.Schema = Schema
	if f.Overlays == nil {
		f.Overlays = []Entry{}
	}
	data, err := json.MarshalIndent(f, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(cfgDir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(cfgDir, "."+FileName+"-")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.Write(append(data, '\n')); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), filepath.Join(cfgDir, FileName))
}

// Find returns the overlay with the name.
func (f File) Find(name string) (Entry, int) {
	for i, o := range f.Overlays {
		if o.Name == name {
			return o, i
		}
	}
	return Entry{}, -1
}

// Root is the folder of the modules of the overlay.
func (o Entry) Root() registry.Root {
	return registry.Root{Source: o.Name, Dir: filepath.Join(o.Path, registry.ModulesDir)}
}

// skip reports whether a name below the folder of an overlay is no content:
// the history of git, and what an editor or the system leaves behind.
func skip(name string) bool {
	return name == ".git" || name == ".DS_Store"
}

// walk calls fn for every file of the overlay, in the order of the paths.
// A link is content by its target text and is never followed; a file that is
// neither a regular file, a folder nor a link is a fault.
func walk(dir string, fn func(rel string, info fs.FileInfo) error) error {
	return filepath.Walk(dir, func(path string, info fs.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if skip(info.Name()) && path != dir {
			if info.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if info.IsDir() {
			return nil
		}
		if !info.Mode().IsRegular() && info.Mode()&fs.ModeSymlink == 0 {
			return fmt.Errorf("%s is not a file, a folder or a link", path)
		}
		rel, err := filepath.Rel(dir, path)
		if err != nil {
			return err
		}
		return fn(filepath.ToSlash(rel), info)
	})
}

// Hash returns the sha256 of the content of the overlay: the path, the
// executable bit and the bytes of every file.
func Hash(dir string) (string, error) {
	sum := sha256.New()
	err := walk(dir, func(rel string, info fs.FileInfo) error {
		path := filepath.Join(dir, filepath.FromSlash(rel))
		if info.Mode()&fs.ModeSymlink != 0 {
			target, err := os.Readlink(path)
			if err != nil {
				return err
			}
			fmt.Fprintf(sum, "L\x00%s\x00%s\x00", rel, target)
			return nil
		}
		fmt.Fprintf(sum, "F\x00%s\x00%t\x00%d\x00", rel, info.Mode()&0o111 != 0, info.Size())
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		defer f.Close()
		_, err = io.Copy(sum, f)
		return err
	})
	if err != nil {
		return "", err
	}
	return hex.EncodeToString(sum.Sum(nil)), nil
}

// Quick returns a hash of the names, sizes, modes and times of the files. It
// reads no file, so every run can afford it; a difference only means that
// Hash must decide.
func Quick(dir string) (string, error) {
	sum := sha256.New()
	err := walk(dir, func(rel string, info fs.FileInfo) error {
		fmt.Fprintf(sum, "%s\x00%d\x00%o\x00%d\x00", rel, info.Size(), info.Mode(), info.ModTime().UnixNano())
		return nil
	})
	if err != nil {
		return "", err
	}
	return hex.EncodeToString(sum.Sum(nil)), nil
}

// Changed reports whether the content differs from what was approved. An
// overlay of its author (--dev) has no approved content. full reads every
// file; without it the files are read only when a name, size or time differs.
func (o Entry) Changed(full bool) (bool, error) {
	if o.Dev {
		return false, nil
	}
	if !full {
		quick, err := Quick(o.Path)
		if err != nil {
			return true, err
		}
		if quick == o.Quick {
			return false, nil
		}
	}
	hash, err := Hash(o.Path)
	if err != nil {
		return true, err
	}
	return hash != o.Hash, nil
}

// Summary is what an overlay brings, in the words that the person approves.
// Every list is sorted.
type Summary struct {
	Modules  []string `json:"modules"`
	Commands []string `json:"commands"`
	// Hooks are "<module>:<hook>".
	Hooks []string `json:"hooks"`
	// Shell lists the modules with code for every new shell.
	Shell []string `json:"shell"`
	// Extends are "<point> (<module>)".
	Extends []string `json:"extends"`
	// Provides are "<module of rigz> (<module>)": the modules it stands in for.
	Provides []string `json:"provides"`
	// Sudo lists the modules that may run commands as root.
	Sudo []string `json:"sudo"`
	// Downloads are "<module>: <id> <version>": the files that a module downloads.
	Downloads []string `json:"downloads"`
	// Apps are the entries of the app catalog that the overlay adds or changes.
	Apps []string `json:"apps"`
	// Lists are "<file> of <owner> (<module>)": the data lists of rigz that
	// the overlay changes.
	Lists []string `json:"lists"`
	// Command is the command name that the overlay asks for ("cli" of one of
	// its modules): a new program on the PATH, so it needs an approval.
	Command string `json:"command,omitempty"`
}

// manifest is the part of a module.json that the summary needs.
type manifest struct {
	ID       string   `json:"id"`
	CLI      string   `json:"cli"`
	Uses     []string `json:"uses"`
	Extends  []string `json:"extends"`
	Provides []string `json:"provides"`
	Groups   map[string]struct {
		Commands map[string]struct {
			Tags    []string `json:"tags"`
			Systems map[string]struct {
				Tags []string `json:"tags"`
			} `json:"systems"`
		} `json:"commands"`
	} `json:"groups"`
}

// Hooks are the files of hooks/ that rigz runs, without the extension.
var hooks = []string{"check", "install", "configure", "update", "uninstall"}

// Describe reads what the overlay in the folder brings. It reads manifests
// and names of files and runs nothing.
func Describe(dir string) (Summary, error) {
	var s Summary
	root := registry.Root{Dir: filepath.Join(dir, registry.ModulesDir)}
	paths, err := root.Manifests()
	if err != nil {
		return s, err
	}
	if len(paths) == 0 {
		return s, fmt.Errorf("%s has no module: an overlay holds %s/<id>/%s", dir, registry.ModulesDir, registry.ManifestName)
	}
	for _, path := range paths {
		data, err := os.ReadFile(path)
		if err != nil {
			return s, err
		}
		var m manifest
		if err := json.Unmarshal(data, &m); err != nil {
			return s, fmt.Errorf("%s: %w", path, err)
		}
		mod := filepath.Dir(path)
		id := filepath.Base(mod)
		s.Modules = append(s.Modules, id)
		if m.CLI != "" {
			if err := registry.ValidCommandName(m.CLI); err != nil {
				return s, fmt.Errorf("%s: %w", path, err)
			}
			if s.Command != "" && s.Command != m.CLI {
				return s, fmt.Errorf("%s: an overlay has one command name, and it has %q and %q", dir, s.Command, m.CLI)
			}
			s.Command = m.CLI
		}
		sudo := false
		for group, g := range m.Groups {
			for name, c := range g.Commands {
				s.Commands = append(s.Commands, group+" "+name)
				sudo = sudo || slices.Contains(c.Tags, "needs-sudo")
				for _, sys := range c.Systems {
					sudo = sudo || slices.Contains(sys.Tags, "needs-sudo")
				}
			}
		}
		if sudo {
			s.Sudo = append(s.Sudo, id)
		}
		for _, hook := range hooks {
			if info, err := os.Stat(filepath.Join(mod, "hooks", hook+".sh")); err == nil && info.Mode().IsRegular() {
				s.Hooks = append(s.Hooks, id+":"+hook)
			}
		}
		if _, err := os.Stat(filepath.Join(mod, "shell", "init.zsh")); err == nil {
			s.Shell = append(s.Shell, id)
		}
		for _, point := range m.Extends {
			s.Extends = append(s.Extends, point+" ("+id+")")
		}
		for _, other := range m.Provides {
			s.Provides = append(s.Provides, other+" ("+id+")")
		}
		downloads, err := pins(filepath.Join(mod, "data", "downloads.json"))
		if err != nil {
			return s, err
		}
		for _, d := range downloads {
			s.Downloads = append(s.Downloads, id+": "+d)
		}
		apps, err := appKeys(filepath.Join(mod, "data"))
		if err != nil {
			return s, err
		}
		s.Apps = append(s.Apps, apps...)
		var names []string
		entries, _ := os.ReadDir(filepath.Join(mod, "data"))
		for _, entry := range entries {
			names = append(names, entry.Name())
		}
		for _, found := range datalist.Find(names, m.Uses) {
			s.Lists = append(s.Lists, found.Name+" of "+found.Owner+" ("+id+")")
		}
	}
	for _, list := range []*[]string{&s.Modules, &s.Commands, &s.Hooks, &s.Shell, &s.Extends, &s.Provides, &s.Sudo, &s.Downloads, &s.Apps, &s.Lists} {
		if *list == nil {
			*list = []string{}
		}
		sort.Strings(*list)
		*list = slices.Compact(*list)
	}
	return s, nil
}

// pins lists "<id> <version>" for every entry of a downloads.json.
func pins(path string) ([]string, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var doc struct {
		Downloads map[string]struct {
			Version string `json:"version"`
		} `json:"downloads"`
	}
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	var out []string
	for id, d := range doc.Downloads {
		out = append(out, id+" "+d.Version)
	}
	return out, nil
}

// AppsPrefix starts the name of a file with entries for the app catalog, in
// the data folder of an overlay module: apps.<system>.json.
const AppsPrefix = "apps."

// appKeys lists "<key> (<system>, <source>)" for every app that the data
// folder adds to the catalog, and "<key> (<system>, left out)" for every app
// that it takes away.
func appKeys(dataDir string) ([]string, error) {
	paths, _ := filepath.Glob(filepath.Join(dataDir, AppsPrefix+"*.json"))
	var out []string
	for _, path := range paths {
		system := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(path), AppsPrefix), ".json")
		data, err := os.ReadFile(path)
		if err != nil {
			return nil, err
		}
		var doc struct {
			Apps []struct {
				Key    string `json:"key"`
				Source string `json:"source"`
			} `json:"apps"`
			Skip []string `json:"skip"`
		}
		if err := json.Unmarshal(data, &doc); err != nil {
			return nil, fmt.Errorf("%s: %w", path, err)
		}
		for _, a := range doc.Apps {
			out = append(out, fmt.Sprintf("%s (%s, %s)", a.Key, system, a.Source))
		}
		for _, key := range doc.Skip {
			out = append(out, fmt.Sprintf("%s (%s, left out)", key, system))
		}
	}
	return out, nil
}

// Part is one heading of a summary with its lines.
type Part struct {
	Title string
	Lines []string
}

// Parts returns the summary under its headings, in the order in which the
// person reads it. The parts after the first three are the ones that let the
// overlay run code or change the machine.
func (s Summary) Parts() []Part {
	return []Part{
		{"Modules", s.Modules},
		{"Commands", s.Commands},
		{"Apps of the catalog", s.Apps},
		{"Hooks (run by rigz setup, doctor and update)", s.Hooks},
		{"Code for every new shell", s.Shell},
		{"Extension points", s.Extends},
		{"Stands in for", s.Provides},
		{"May run commands as root", s.Sudo},
		{"Downloads", s.Downloads},
		{"Lists of what rigz installs", s.Lists},
		{"A command name on the PATH", s.commandLines()},
	}
}

func (s Summary) commandLines() []string {
	if s.Command == "" {
		return nil
	}
	return []string{s.Command + " (and " + s.Command + registry.HelpSuffix + " for the help of one command)"}
}

// New lists what the summary has and the approved one does not, of the parts
// that need a new approval: a hook, code for the shell, an extension point, a
// module it stands in for, root rights, a download and a list that it changes.
func (s Summary) New(approved Summary) []string {
	var out []string
	now, old := s.Parts(), approved.Parts()
	for i := 3; i < len(now); i++ {
		for _, line := range now[i].Lines {
			if !slices.Contains(old[i].Lines, line) {
				out = append(out, now[i].Title+": "+line)
			}
		}
	}
	return out
}

// Copy copies the content of an overlay from one folder to a new one, without
// the history of git. A link that points outside the overlay is refused: the
// copy must be all of what was approved.
func Copy(from, to string) error {
	if err := os.MkdirAll(to, 0o700); err != nil {
		return err
	}
	return walk(from, func(rel string, info fs.FileInfo) error {
		src, dst := filepath.Join(from, filepath.FromSlash(rel)), filepath.Join(to, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		if info.Mode()&fs.ModeSymlink != 0 {
			target, err := os.Readlink(src)
			if err != nil {
				return err
			}
			if filepath.IsAbs(target) || !filepath.IsLocal(filepath.Join(filepath.Dir(rel), target)) {
				return fmt.Errorf("the link %s points outside the overlay", rel)
			}
			return os.Symlink(target, dst)
		}
		in, err := os.Open(src)
		if err != nil {
			return err
		}
		defer in.Close()
		mode := fs.FileMode(0o644)
		if info.Mode()&0o111 != 0 {
			mode = 0o755
		}
		out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
		if err != nil {
			return err
		}
		if _, err := io.Copy(out, in); err != nil {
			out.Close()
			return err
		}
		return out.Close()
	})
}
