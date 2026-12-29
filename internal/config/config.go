// Package config reads and writes the local file of rigz: what this one
// machine changes, such as the modules it leaves out.
// docs/design.md, "State, configuration and environment".
package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"sort"
)

// Schema is the version of the local file.
const Schema = 1

// File is the local file, config.json.
type File struct {
	Schema  int     `json:"schema"`
	Modules Modules `json:"modules"`
}

// Modules is the part of the local file about modules.
type Modules struct {
	// Disabled lists the ids of the modules that this machine leaves out.
	Disabled []string `json:"disabled"`
}

// Dir is the configuration folder of rigz: ~/.config/rigz, or the place that
// XDG_CONFIG_HOME moves it to.
func Dir(getenv func(string) string) (string, error) {
	if dir := getenv("XDG_CONFIG_HOME"); filepath.IsAbs(dir) {
		return filepath.Join(dir, "rigz"), nil
	}
	home := getenv("HOME")
	if !filepath.IsAbs(home) {
		return "", errors.New("HOME is not set, so rigz has no place for its configuration")
	}
	return filepath.Join(home, ".config", "rigz"), nil
}

// Path is the local file in the configuration folder.
func Path(dir string) string {
	return filepath.Join(dir, "config.json")
}

// Load reads the local file. A machine without one has an empty file.
func Load(path string) (File, error) {
	f := File{Schema: Schema}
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
	return f, nil
}

// Save writes the local file in one step, so that a second rigz reads the old
// file or the new one, never a part.
func Save(path string, f File) error {
	f.Schema = Schema
	if f.Modules.Disabled == nil {
		f.Modules.Disabled = []string{}
	}
	sort.Strings(f.Modules.Disabled)
	f.Modules.Disabled = slices.Compact(f.Modules.Disabled)
	data, err := json.MarshalIndent(f, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".config-*")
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
	return os.Rename(tmp.Name(), path)
}

// Disable adds the id to the disabled modules; Enable removes it.
func (f *File) Disable(id string) {
	if !slices.Contains(f.Modules.Disabled, id) {
		f.Modules.Disabled = append(f.Modules.Disabled, id)
	}
}

// Enable removes the id from the disabled modules.
func (f *File) Enable(id string) {
	f.Modules.Disabled = slices.DeleteFunc(f.Modules.Disabled, func(s string) bool { return s == id })
}
