// Package registry reads the commands of both systems from the manifest of
// every module (modules/<id>/module.json): a fragment of the registry with the
// id of the module. lib/registry.sh reads the same files for shell code.
package registry

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
)

// CoreGroup holds the commands that take no group word: rigz setup, not rigz core setup.
const CoreGroup = "core"

// Entry is what a command is on one system.
type Entry struct {
	Desc string `json:"desc"`
	Args []Arg  `json:"args"`
}

// Arg is one argument or flag of a command, by its name as the help shows it:
// "-n, --dry-run" or "[path...]".
type Arg struct {
	Name string `json:"name"`
}

// Command is one entry of the registry.
type Command struct {
	Entry
	// OS lists the one system of a command that the other system does not have.
	OS []string `json:"os"`
	// Host lists what the command needs of the machine beyond its system
	// (platform.HostNeeds), when the rest of its module does not need it.
	Host []string `json:"host"`
	// Systems holds one entry per system, for a command whose flags differ.
	Systems map[string]Entry `json:"systems"`
	// Builtin marks a command that the binary runs itself; it has no entry script.
	Builtin bool `json:"builtin"`
	// Module is the id of the module that owns the command, and Dir its folder.
	Module string `json:"-"`
	Dir    string `json:"-"`
}

// Group is a set of commands under one word.
type Group struct {
	Title    string             `json:"title"`
	Desc     string             `json:"desc"`
	Commands map[string]Command `json:"commands"`
}

// Registry is every command, by group.
type Registry struct {
	Groups map[string]Group `json:"groups"`
}

// manifest is the part of a module.json that the registry needs.
type manifest struct {
	ID       string           `json:"id"`
	Provides []string         `json:"provides"`
	Groups   map[string]Group `json:"groups"`
}

// CoreSource is the source of the modules of rigz itself.
const CoreSource = "core"

// Root is one folder of module folders: that of rigz itself, or that of an
// overlay. The core is first, then the overlays in the order of their registration.
type Root struct {
	// Source is "core", or the name of the overlay.
	Source string
	// Dir holds one folder per module.
	Dir string
}

// CoreRoot is the root of the modules of rigz itself, below its folder.
func CoreRoot(dir string) Root {
	return Root{Source: CoreSource, Dir: filepath.Join(dir, ModulesDir)}
}

// Manifests lists the manifests of a root, by path.
func (r Root) Manifests() ([]string, error) {
	paths, err := filepath.Glob(filepath.Join(r.Dir, "*", ManifestName))
	sort.Strings(paths)
	return paths, err
}

// ModulesDir is the folder of the modules, below the root.
const ModulesDir = "modules"

// ManifestName is the file that makes a folder a module.
const ManifestName = "module.json"

var idPattern = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)

// Load reads the registry of the rigz root, without an overlay.
func Load(root string) (*Registry, error) {
	r, _, err := LoadAll([]Root{CoreRoot(root)}, nil)
	return r, err
}

// LoadAll reads the registry of every root. A fault in a module of rigz itself
// is an error. A fault in a module of an overlay leaves that one module out:
// the result names its folder and the reason, and every other module keeps
// working (docs/design.md, "Validation"). skipped lists the modules that the
// local file leaves out: an overlay module may take the command names of such
// a module when it names the id in "provides".
func LoadAll(roots []Root, skipped []string) (*Registry, map[string]string, error) {
	r := Registry{Groups: map[string]Group{}}
	faults := map[string]string{}
	ids := map[string]string{}
	for _, root := range roots {
		paths, err := root.Manifests()
		if err != nil {
			return nil, nil, err
		}
		if root.Source == CoreSource && len(paths) == 0 {
			return nil, nil, fmt.Errorf("no module in %s", root.Dir)
		}
		for _, path := range paths {
			err := r.add(path, ids, skipped, root.Source != CoreSource)
			switch {
			case err == nil:
			case root.Source == CoreSource:
				return nil, nil, err
			default:
				faults[filepath.Dir(path)] = err.Error()
			}
		}
	}
	return &r, faults, nil
}

// add merges the manifest of one module. A group takes its title from the
// first manifest that gives one; a command that two modules name is a fault
// that names both, because the order of the folders must not decide which runs.
// Nothing is merged when the manifest has a fault.
// ValidName reports whether name can be the id of a module, or the name of a
// group or a command: a lower-case letter, then lower-case letters, digits
// and dashes.
func ValidName(name string) bool {
	return idPattern.MatchString(name)
}

func (r *Registry) add(path string, ids map[string]string, skipped []string, overlay bool) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var m manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return fmt.Errorf("%s: %w", path, err)
	}
	dir := filepath.Dir(path)
	folder := filepath.Base(dir)
	if !idPattern.MatchString(m.ID) {
		return fmt.Errorf("%s: the id %q must match %s", path, m.ID, idPattern)
	}
	if m.ID != folder {
		return fmt.Errorf("%s: the id %q must be the name of the folder, %q", path, m.ID, folder)
	}
	if other, ok := ids[m.ID]; ok {
		return fmt.Errorf("the id %q is already the module in %s", m.ID, other)
	}
	if overlay && m.ID == CoreGroup {
		return fmt.Errorf("an overlay cannot have a module with the id %q", CoreGroup)
	}
	// A group and a command are words on a command line, names of files and
	// names of recipes: a name with a space, a quote or a line end would be code
	// in a generated justfile and in the startup of a shell.
	for name, g := range m.Groups {
		if !ValidName(name) {
			return fmt.Errorf("%s: the group %q must match %s", path, name, idPattern)
		}
		for cmdName := range g.Commands {
			if !ValidName(cmdName) {
				return fmt.Errorf("%s: the command %q of the group %s must match %s", path, cmdName, name, idPattern)
			}
		}
	}
	// An overlay module stands in for a module that the local file leaves out,
	// when it names that module in "provides". Only then may it take its commands.
	replaces := func(other string) bool {
		return overlay && slices.Contains(skipped, other) && slices.Contains(m.Provides, other)
	}
	for name, g := range m.Groups {
		if overlay && name == CoreGroup && len(g.Commands) > 0 {
			return fmt.Errorf("the module %s is of an overlay and cannot add a command without a group", m.ID)
		}
		for cmdName := range g.Commands {
			if other, ok := r.Groups[name].Commands[cmdName]; ok && !replaces(other.Module) {
				return fmt.Errorf("the command %q of the group %q is in two modules: %s and %s", cmdName, name, other.Module, m.ID)
			}
		}
	}
	ids[m.ID] = dir
	for name, g := range m.Groups {
		have := r.Groups[name]
		if have.Title == "" {
			have.Title = g.Title
		}
		if have.Desc == "" {
			have.Desc = g.Desc
		}
		if have.Commands == nil {
			have.Commands = map[string]Command{}
		}
		for cmdName, cmd := range g.Commands {
			cmd.Module, cmd.Dir = m.ID, dir
			have.Commands[cmdName] = cmd
		}
		r.Groups[name] = have
	}
	return nil
}

// On reports whether the command exists on the system, and its entry there.
func (c Command) On(system string) (Entry, bool) {
	if c.Systems != nil {
		e, ok := c.Systems[system]
		return e, ok
	}
	if len(c.OS) > 0 && !slices.Contains(c.OS, system) {
		return Entry{}, false
	}
	return c.Entry, true
}

// Only names the systems of a command that the given system does not have.
func (c Command) Only() []string {
	if c.Systems != nil {
		names := make([]string, 0, len(c.Systems))
		for name := range c.Systems {
			names = append(names, name)
		}
		sort.Strings(names)
		return names
	}
	return c.OS
}

// GroupNames returns the groups in order, without the core group.
func (r *Registry) GroupNames() []string {
	names := make([]string, 0, len(r.Groups))
	for name := range r.Groups {
		if name != CoreGroup {
			names = append(names, name)
		}
	}
	sort.Strings(names)
	return names
}

// CommandNames returns the commands of a group in order.
func (g Group) CommandNames() []string {
	names := make([]string, 0, len(g.Commands))
	for name := range g.Commands {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

// Script returns the path of the entry script of a command. It has the name of
// the command and is in the folder of its module.
func Script(command string, cmd Command) string {
	return filepath.Join(cmd.Dir, command+".sh")
}
