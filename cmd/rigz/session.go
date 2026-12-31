package main

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/igorlino/rigz/internal/config"
	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/overlay"
	"github.com/igorlino/rigz/internal/platform"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

// session is what a command knows about the machine: the root, the commands,
// the modules in the order of their hooks, and the local file.
type session struct {
	dir    string
	reg    *registry.Registry
	from   source
	system string
	// host is what the machine has beyond its system (platform.Host).
	host    []string
	modules []module.Module
	// state is the state folder of rigz; cfgPath is the local file.
	state, cfgPath string
	cfg            config.File
	// roots are the folders of modules: the core, then every overlay.
	roots []registry.Root
	// overlays are the registered overlays, and cfgDir the folder of their list.
	overlays []overlayState
	cfgDir   string
	// lists are the lists that an overlay changes, read once for a run.
	lists *mergedLists
}

// overlayState is a registered overlay and why rigz leaves it out, if it does.
type overlayState struct {
	overlay.Entry
	// Reason is empty for an overlay that is in use.
	Reason string
}

// overlayRoots reads the list of the overlays and decides which are in use.
// An overlay whose folder is gone, or whose content is not what the person
// approved, is left out with the reason; it never stops rigz. full reads every
// file of every overlay; without it a run compares names, sizes and times.
func overlayRoots(cfgDir string, full bool) ([]overlayState, error) {
	list, err := overlay.Load(cfgDir)
	if err != nil {
		return nil, err
	}
	out := make([]overlayState, 0, len(list.Overlays))
	for _, o := range list.Overlays {
		st := overlayState{Entry: o}
		if info, err := os.Stat(o.Root().Dir); err != nil || !info.IsDir() {
			st.Reason = "its folder " + o.Path + " has no modules"
		} else if changed, err := o.Changed(full); err != nil {
			st.Reason = "its content cannot be read: " + err.Error()
		} else if changed {
			st.Reason = "changed since approval (look at the difference and approve it: rigz overlay update " + o.Name + ")"
		}
		out = append(out, st)
	}
	return out, nil
}

// loadModules reads the commands and the modules of the core and of the
// overlays in use. The modules of an overlay that is left out are listed as
// disabled, with the reason of the overlay.
func loadModules(dir, system string, host, skipped []string, overlays []overlayState) (*registry.Registry, []module.Module, []registry.Root, error) {
	roots := []registry.Root{registry.CoreRoot(dir)}
	all := slices.Clone(roots)
	out := map[string]string{}
	for _, o := range overlays {
		all = append(all, o.Root())
		if o.Reason == "" {
			roots = append(roots, o.Root())
			continue
		}
		paths, _ := o.Root().Manifests()
		for _, path := range paths {
			out[filepath.Dir(path)] = "the overlay " + o.Name + " is left out: " + o.Reason
		}
	}
	reg, faults, err := registry.LoadAll(roots, skipped)
	if err != nil {
		return nil, nil, nil, err
	}
	for folder, reason := range out {
		faults[folder] = reason
	}
	modules, err := module.Load(all, system, skipped, faults, host...)
	registerLists(modules)
	return reg, modules, roots, err
}

// open reads the root, the local file and the modules. On an error it prints
// the reason and returns the exit code.
func open(e env) (*session, int) {
	return openWith(e, false)
}

// openWith is open; with full it reads every file of every overlay and
// compares it with what was approved. A run that changes the machine or runs
// a command as root does that (docs/security.md, "Overlays").
func openWith(e env, full bool) (*session, int) {
	dir, _, from, err := root(e)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return nil, exit.Refused
	}
	s := &session{dir: dir, from: from, system: platform.OS(e.getenv), host: platform.Host(e.getenv)}
	if s.state, err = stateDir(e.getenv); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return nil, exit.Refused
	}
	cfgDir, err := config.Dir(e.getenv)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return nil, exit.Refused
	}
	s.cfgDir, s.cfgPath = cfgDir, config.Path(cfgDir)
	if s.cfg, err = config.Load(s.cfgPath); err != nil {
		fmt.Fprintf(e.stderr, "rigz: the local file cannot be read: %v\n", err)
		return nil, exit.Failed
	}
	if s.overlays, err = overlayRoots(cfgDir, full); err != nil {
		fmt.Fprintf(e.stderr, "rigz: the list of the overlays cannot be read: %v\n", err)
		return nil, exit.Failed
	}
	if s.reg, s.modules, s.roots, err = loadModules(dir, s.system, s.host, s.cfg.Modules.Disabled, s.overlays); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return nil, exit.Failed
	}
	return s, exit.OK
}

// enabled lists the ids of the enabled modules.
func (s *session) enabled() []string {
	var ids []string
	for _, m := range s.modules {
		if m.Enabled {
			ids = append(ids, m.ID)
		}
	}
	return ids
}

// scriptEnv is the environment of an entry script or a hook of the module.
func (s *session) scriptEnv(e env, m module.Module) []string {
	out := engine.ScriptEnv(e.environ(), s.dir, e.self, m, filepath.Join(s.state, "modules", m.ID), s.enabled())
	out = append(out, engine.ModuleVars(s.modules)...)
	return append(out, s.listVars(e, m)...)
}

// notice says that the modules of a checkout run. A checkout is not checked
// against the binary, so every run of a command names it.
func (s *session) notice(e env) {
	if s.from == fromCheckout {
		fmt.Fprintf(e.stderr, "rigz: running the modules of the checkout %s (RIGZ_ROOT), not those of the binary.\n", s.dir)
	}
	for _, o := range s.overlays {
		if o.Reason != "" {
			fmt.Fprintf(e.stderr, "rigz: the overlay %s is left out: %s\n", o.Name, o.Reason)
		}
	}
}

// pick returns the enabled modules that the words name, in the order of the
// hooks. A word is the id of a module, or a group, which names every module
// with a command in it. Without a word it returns every enabled module.
func (s *session) pick(words []string) ([]module.Module, error) {
	if len(words) == 0 {
		var out []module.Module
		for _, m := range s.modules {
			if m.Enabled {
				out = append(out, m)
			}
		}
		return out, nil
	}
	want := map[string]bool{}
	for _, word := range words {
		if m, ok := module.Find(s.modules, word); ok {
			if !m.Enabled {
				return nil, fmt.Errorf("the module %s is disabled: %s", m.ID, m.Reason)
			}
			want[m.ID] = true
			continue
		}
		group, ok := s.reg.Groups[word]
		if !ok || word == registry.CoreGroup {
			return nil, fmt.Errorf("%q is not a module and not a group (see: rigz module list)", word)
		}
		for _, cmd := range group.Commands {
			want[cmd.Module] = true
		}
	}
	var out []module.Module
	for _, m := range s.modules {
		if m.Enabled && want[m.ID] {
			out = append(out, m)
		}
	}
	return out, nil
}

// ask prints a question and reads yes or no from the terminal. No is the
// answer of an empty line and of anything that is not yes.
func ask(e env, question string) bool {
	// A question can name a folder or a command that rigz did not write. It is one row.
	fmt.Fprintf(e.stderr, "%s [y/N] ", termtext.Line(question))
	line, _ := bufio.NewReader(e.stdin).ReadString('\n')
	answer := strings.ToLower(strings.TrimSpace(line))
	return answer == "y" || answer == "yes"
}

// interactive reports whether rigz may ask a person: a terminal is there, and
// RIGZ_NONINTERACTIVE is not set.
func interactive(e env) bool {
	return e.getenv("RIGZ_NONINTERACTIVE") != "1" && e.isTerminal()
}
