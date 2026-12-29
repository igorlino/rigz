package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/igorlino/rigz/internal/datalist"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/registry"
)

// registerLists tells the check and the summary of an overlay which data
// files change a list: the lists of the modules of rigz.
func registerLists(modules []module.Module) {
	for _, m := range modules {
		if m.Source == registry.CoreSource {
			datalist.Register(m.ID, m.Lists)
		}
	}
}

// mergedLists are the lists that an overlay changes: one line
// "<file><tab><path>" for each, and what there is to say about the files of
// the overlays, by the id of the owner of the list.
type mergedLists struct {
	lines []string
	// left has one line "<file><tab><path>" for every list: the record of
	// what left it (datalist.Left).
	left  []string
	paths map[string]string
	notes map[string][]string
}

// listVars is RIGZ_LISTS for a script: one line "<file><tab><path>" for every
// list of a module of rigz that an overlay changes. The path is a copy of the
// list in the state folder, with the files of the overlays applied; a list
// that no overlay changes has no line, and the script reads the file of the
// module. Every script gets every line, because a script of one module starts
// a script of another (the audit starts the one of VS Code), and that one
// must read the same list as when a person starts it. What is wrong in a file
// of an overlay goes to stderr once, with the first script of the owner.
func (s *session) listVars(e env, m module.Module) []string {
	if s.lists == nil {
		s.lists = s.mergeLists()
	}
	for _, note := range s.lists.notes[m.ID] {
		fmt.Fprintf(e.stderr, "rigz: %s\n", note)
	}
	delete(s.lists.notes, m.ID)
	return []string{
		"RIGZ_LISTS=" + strings.Join(s.lists.lines, "\n"),
		"RIGZ_LISTS_LEFT=" + strings.Join(s.lists.left, "\n"),
	}
}

// listPath is the file that a list of the module is read from: the copy with
// the files of the overlays applied, or the file of the module.
func (s *session) listPath(m module.Module, name string) string {
	if s.lists == nil {
		s.lists = s.mergeLists()
	}
	if path, ok := s.lists.paths[name]; ok {
		return path
	}
	return filepath.Join(m.Dir, "data", name)
}

func (s *session) mergeLists() *mergedLists {
	out := &mergedLists{paths: map[string]string{}, notes: map[string][]string{}}
	for _, m := range s.modules {
		// Only a module of rigz owns a list. A "lists" in the manifest of an
		// overlay is not read: nobody approved what it would write.
		if !m.Enabled || m.Source != registry.CoreSource {
			continue
		}
		note := func(format string, args ...any) {
			out.notes[m.ID] = append(out.notes[m.ID], fmt.Sprintf(format, args...))
		}
		for _, spec := range m.Lists {
			name := spec.Name(s.system)
			if spec.ValidFile() != nil || !filepath.IsLocal(name) {
				continue
			}
			if _, taken := out.paths[name]; taken {
				continue
			}
			var extras []datalist.Extra
			// whole is false when a file of an overlay is not read: its entries
			// are then missing from the list, and they have not left it.
			whole := true
			for _, other := range s.modules {
				if !other.Enabled || other.Source == registry.CoreSource {
					continue
				}
				file := filepath.Join(other.Dir, "data", name)
				data, err := os.ReadFile(file)
				if err != nil {
					continue
				}
				if !slices.Contains(other.Uses, m.ID) {
					note("%s is not read: the module %s does not name %s in \"uses\"", file, other.ID, m.ID)
					whole = false
					continue
				}
				extras = append(extras, datalist.Extra{Overlay: other.Source, Module: other.ID, File: file, Data: data})
			}
			base, err := os.ReadFile(filepath.Join(m.Dir, "data", name))
			if err != nil {
				continue
			}
			path := filepath.Join(s.state, "lists", m.ID, name)
			current := base
			if len(extras) > 0 {
				seen := loadSeen(path + seenSuffix)
				merged, notes, err := datalist.Merge(spec, base, extras, seen)
				saveSeen(path+seenSuffix, seen)
				out.notes[m.ID] = append(out.notes[m.ID], notes...)
				for _, n := range notes {
					whole = whole && !strings.Contains(n, datalist.LeftOut)
				}
				if err != nil {
					note("%s of %s: %v; the overlays do not change it", name, m.ID, err)
					whole = false
				} else if err := writeIfChanged(path, merged); err != nil {
					note("%v; the overlays do not change %s", err, name)
					whole = false
				} else {
					current = merged
					out.lines = append(out.lines, name+"\t"+path)
					out.paths[name] = path
				}
			}
			if record := recordLeft(spec, path+leftSuffix, current, whole); record != "" {
				out.left = append(out.left, name+"\t"+record)
			}
		}
	}
	return out
}

// writeIfChanged puts data in path in one step, and leaves a file with the
// same content alone, so that two runs at the same time see a whole file.
func writeIfChanged(path string, data []byte) error {
	if have, err := os.ReadFile(path); err == nil && bytes.Equal(have, data) {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".list-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Chmod(tmp.Name(), 0o644); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// seenSuffix ends the name of the file that remembers, beside the copy of a
// list, which entries of rigz an overlay put its own in the place of.
const seenSuffix = ".seen.json"

// leftSuffix is added to the path of a list in the state folder: the record
// of what left the list.
const leftSuffix = ".left.json"

// recordLeft brings the record of what left a list up to date and gives its
// path, or "" when there is none. With whole false the record is read and not
// changed: a list that misses the entries of an overlay because its file has
// a fault must not make them look as if they had left.
func recordLeft(spec datalist.Spec, path string, current []byte, whole bool) string {
	var left datalist.Left
	data, err := os.ReadFile(path)
	exists := err == nil
	if exists && json.Unmarshal(data, &left) != nil {
		left = datalist.Left{}
	}
	if !whole {
		if exists {
			return path
		}
		return ""
	}
	keys, err := datalist.Entries(spec, current)
	if err != nil {
		if exists {
			return path
		}
		return ""
	}
	changed := left.Update(keys, time.Now().Format("2006-01-02"))
	changed = left.Forget(spec.Renamed, keys) || changed
	if changed || !exists {
		out, err := json.MarshalIndent(left, "", "  ")
		if err != nil || writeIfChanged(path, append(out, '\n')) != nil {
			return ""
		}
	}
	return path
}

func loadSeen(path string) datalist.Seen {
	seen := datalist.Seen{}
	if data, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(data, &seen)
	}
	return seen
}

// saveSeen keeps the record. A record that cannot be written costs only the
// note about a changed entry, so the fault is not reported.
func saveSeen(path string, seen datalist.Seen) {
	if len(seen) == 0 {
		return
	}
	if data, err := json.MarshalIndent(seen, "", "  "); err == nil {
		_ = writeIfChanged(path, append(data, '\n'))
	}
}
