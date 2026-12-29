package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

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

// listVars is RIGZ_LISTS for a script of the module: one line
// "<file><tab><path>" for every list of the module that an overlay changes.
// The path is a copy of the list in the state folder, with the files of the
// overlays applied; a list that no overlay changes has no line, and the
// script reads the file of the module. What is wrong in a file of an overlay
// goes to stderr, and that file is left out.
func (s *session) listVars(e env, m module.Module) string {
	var lines []string
	for _, spec := range m.Lists {
		name := spec.Name(s.system)
		var extras []datalist.Extra
		for _, other := range s.modules {
			if !other.Enabled || other.Source == registry.CoreSource || other.ID == m.ID {
				continue
			}
			file := filepath.Join(other.Dir, "data", name)
			data, err := os.ReadFile(file)
			if err != nil {
				continue
			}
			if !slices.Contains(other.Uses, m.ID) {
				fmt.Fprintf(e.stderr, "rigz: %s is not read: the module %s does not name %s in \"uses\"\n", file, other.ID, m.ID)
				continue
			}
			extras = append(extras, datalist.Extra{Overlay: other.Source, Module: other.ID, File: file, Data: data})
		}
		if len(extras) == 0 {
			continue
		}
		base, err := os.ReadFile(filepath.Join(m.Dir, "data", name))
		if err != nil {
			continue
		}
		path := filepath.Join(s.state, "lists", m.ID, name)
		seen := loadSeen(path + seenSuffix)
		merged, notes, err := datalist.Merge(spec, base, extras, seen)
		saveSeen(path+seenSuffix, seen)
		for _, note := range notes {
			fmt.Fprintf(e.stderr, "rigz: %s\n", note)
		}
		if err != nil {
			fmt.Fprintf(e.stderr, "rigz: %s of %s: %v; the overlays do not change it\n", name, m.ID, err)
			continue
		}
		if err := writeIfChanged(path, merged); err != nil {
			fmt.Fprintf(e.stderr, "rigz: %v; the overlays do not change %s\n", err, name)
			continue
		}
		lines = append(lines, name+"\t"+path)
	}
	return "RIGZ_LISTS=" + strings.Join(lines, "\n")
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
