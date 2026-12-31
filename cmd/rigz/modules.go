package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/igorlino/rigz/internal/config"
	"github.com/igorlino/rigz/internal/coreroot"
	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/overlay"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

const moduleUsage = `Usage:
  rigz module list [-j]            the modules, their state and their hooks
  rigz module enable <id>          load the module again
  rigz module disable <id> [-y]    stop loading the module; change nothing that is installed
  rigz module remove <id> [-y] [-n]
                                   run the uninstall hook of the module, then disable it
  rigz module check <folder> [--strict]
                                   check a module, or every module of an overlay or a checkout:
                                   the manifest, the scripts, the data and the lint of the shell code
  rigz module test <folder>        run the tests of a module, or of every module of an overlay:
                                   tests/test-*.sh, each in a temporary home folder in which the
                                   overlay is in use, so that a test can call its commands

Flags:
  -j, --json     Print JSON
  -y, --yes      Answer yes to the confirmation
  -n, --dry-run  remove: print what would change; change nothing
      --strict   check: fail when a part of the check is left out, because zsh, bash, jq or
                 shellcheck is missing; without it, the check names the part and goes on
  -h, --help     Print this help

A module is disabled in the local file, ~/.config/rigz/config.json.
'module test' runs the tests of the folder as you: they are code of the folder. It registers
nothing, and the configuration and the state of rigz that a test sees are temporary.
`

// runModule handles "rigz module <command>".
func runModule(args []string, e env) int {
	if len(args) == 0 || args[0] == "-h" || args[0] == "--help" {
		fmt.Fprint(e.stdout, moduleUsage)
		return exit.OK
	}
	var words []string
	var asJSON, yes, dryRun, strict bool
	for _, a := range args[1:] {
		switch a {
		case "-j", "--json":
			asJSON = true
		case "-y", "--yes":
			yes = true
		case "-n", "--dry-run":
			dryRun = true
		case "--strict":
			strict = true
		case "-h", "--help":
			fmt.Fprint(e.stdout, moduleUsage)
			return exit.OK
		default:
			if strings.HasPrefix(a, "-") {
				fmt.Fprintf(e.stderr, "rigz: module %s has no flag %s\n%s", args[0], a, moduleUsage)
				return exit.Usage
			}
			words = append(words, a)
		}
	}
	s, code := open(e)
	if s == nil {
		return code
	}
	// The author of an overlay runs "module check" and "module list" after a
	// change of a manifest, and reads the help of the command name next.
	refreshNames(s)
	if args[0] == "check" {
		if len(words) != 1 {
			fmt.Fprint(e.stderr, "rigz: module check takes one folder.\n"+moduleUsage)
			return exit.Usage
		}
		return moduleCheck(e, s, words[0], strict)
	}
	if strict {
		fmt.Fprintf(e.stderr, "rigz: module %s has no flag --strict\n%s", args[0], moduleUsage)
		return exit.Usage
	}
	if args[0] == "test" {
		if len(words) != 1 {
			fmt.Fprint(e.stderr, "rigz: module test takes one folder.\n"+moduleUsage)
			return exit.Usage
		}
		return moduleTest(e, s, words[0])
	}
	s.notice(e)
	if args[0] == "list" {
		if len(words) > 0 {
			fmt.Fprint(e.stderr, "rigz: module list takes no word.\n"+moduleUsage)
			return exit.Usage
		}
		return moduleList(e, s, asJSON)
	}
	if args[0] != "enable" && args[0] != "disable" && args[0] != "remove" {
		fmt.Fprintf(e.stderr, "rigz: module has no command %q\n%s", args[0], moduleUsage)
		return exit.Usage
	}
	if len(words) != 1 {
		fmt.Fprintf(e.stderr, "rigz: module %s takes the id of one module.\n%s", args[0], moduleUsage)
		return exit.Usage
	}
	m, ok := module.Find(s.modules, words[0])
	if !ok {
		fmt.Fprintf(e.stderr, "rigz: %q is not a module (see: rigz module list)\n", words[0])
		return exit.Usage
	}
	switch args[0] {
	case "enable":
		s.cfg.Enable(m.ID)
		if err := config.Save(s.cfgPath, s.cfg); err != nil {
			fmt.Fprintf(e.stderr, "rigz: %v\n", err)
			return exit.Failed
		}
		fmt.Fprintf(e.stdout, "Enabled %s. Install what it needs: rigz setup %s\n", m.ID, m.ID)
		return exit.OK
	case "disable":
		return moduleDisable(e, s, m, yes)
	}
	return moduleRemove(e, s, m, yes, dryRun)
}

// moduleList prints every module with its state.
func moduleList(e env, s *session, asJSON bool) int {
	if asJSON {
		doc := struct {
			Schema  int             `json:"schema"`
			Modules []module.Module `json:"modules"`
		}{engine.Schema, s.modules}
		enc := json.NewEncoder(e.stdout)
		enc.SetIndent("", "  ")
		enc.SetEscapeHTML(false)
		_ = enc.Encode(doc)
		return exit.OK
	}
	for _, m := range s.modules {
		state := "enabled"
		if !m.Enabled {
			state = "disabled: " + m.Reason
		}
		hooks := strings.Join(m.Hooks, " ")
		if hooks == "" {
			hooks = "-"
		}
		if m.Source != registry.CoreSource {
			state += "  [overlay " + m.Source + "]"
		}
		if len(m.Extends) > 0 {
			state += "  [extends " + strings.Join(m.Extends, ", ") + "]"
		}
		if len(m.Provides) > 0 {
			state += "  [stands in for " + strings.Join(m.Provides, ", ") + "]"
		}
		fmt.Fprintf(e.stdout, "%-16s %-34s %s\n", termtext.Line(m.ID), hooks, termtext.Line(state))
	}
	return exit.OK
}

// confirm asks before a change that takes something away. Without a terminal
// it needs --yes, and exits 3 without it.
func confirm(e env, yes bool, question string) int {
	if yes {
		return exit.OK
	}
	if !interactive(e) {
		fmt.Fprintf(e.stderr, "rigz: %s\nNobody can answer here: run it in a terminal, or add --yes.\n", question)
		return exit.NeedsPerson
	}
	if !ask(e, question) {
		fmt.Fprintln(e.stderr, "rigz: stopped, nothing was changed.")
		return exit.Refused
	}
	return exit.OK
}

// moduleDisable writes the module to the local file. The modules that require
// it stop loading too, so rigz names them and asks first.
func moduleDisable(e env, s *session, m module.Module, yes bool) int {
	if m.ID == "core" {
		fmt.Fprintln(e.stderr, "rigz: the core module holds rigz itself and cannot be disabled.")
		return exit.Refused
	}
	if needs := module.Dependents(s.modules, m.ID); len(needs) > 0 && m.Enabled {
		if code := confirm(e, yes, fmt.Sprintf("These modules require %s and stop loading with it: %s. Disable %s?", m.ID, strings.Join(needs, ", "), m.ID)); code != exit.OK {
			return code
		}
	}
	s.cfg.Disable(m.ID)
	if err := config.Save(s.cfgPath, s.cfg); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	fmt.Fprintf(e.stdout, "Disabled %s. What it installed is still there (remove it: rigz module enable %s, then rigz module remove %s).\n", m.ID, m.ID, m.ID)
	return exit.OK
}

// moduleRemove runs the uninstall hook, then disables the module. A module
// that an enabled module requires is not removed, and a module whose hook
// failed stays enabled.
func moduleRemove(e env, s *session, m module.Module, yes, dryRun bool) int {
	if m.ID == "core" {
		fmt.Fprintln(e.stderr, "rigz: the core module holds rigz itself and cannot be removed (rigz setup --uninstall removes what it wrote).")
		return exit.Refused
	}
	if !m.Enabled {
		fmt.Fprintf(e.stderr, "rigz: the module %s is disabled: %s\n", m.ID, m.Reason)
		return exit.Refused
	}
	if needs := module.Dependents(s.modules, m.ID); len(needs) > 0 {
		fmt.Fprintf(e.stderr, "rigz: these enabled modules require %s: %s. Remove or disable them first.\n", m.ID, strings.Join(needs, ", "))
		return exit.Refused
	}
	if !dryRun {
		if code := confirm(e, yes, fmt.Sprintf("Remove what the module %s installed and configured, and disable it?", m.ID)); code != exit.OK {
			return code
		}
	}
	r, _, code := newRun(e, "module remove", runFlags{dryRun: dryRun, words: []string{m.ID}})
	if r == nil {
		return code
	}
	if m.Has(module.Uninstall) {
		stop, code := r.sudo([]module.Module{m}, module.Uninstall)
		if code != exit.OK {
			return code
		}
		res := r.live(m, module.Uninstall)
		stop()
		if !res.Good() || dryRun {
			if res.Status == engine.Skipped {
				r.print.result(res, true, "")
			}
			return engine.Exit(r.results)
		}
	} else if dryRun {
		fmt.Fprintf(e.stdout, "%s has no uninstall hook: rigz would only disable it.\n", m.ID)
		return exit.OK
	}
	s.cfg.Disable(m.ID)
	if err := config.Save(s.cfgPath, s.cfg); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	// The state folder is of this module alone.
	_ = os.RemoveAll(filepath.Join(s.state, "modules", m.ID))
	fmt.Fprintf(e.stdout, "Removed and disabled %s.\n", m.ID)
	return exit.OK
}

// moduleCheck checks one module, or every module below a folder with
// modules/: the files (module.Verify), the code for the shell, and the two
// lints of the shell scripts. It changes nothing and runs no script of the module.
// A part whose program is missing is left out by name; with strict, that is a
// fault, so that a run in CI cannot pass without the part.
func moduleCheck(e env, s *session, path string, strict bool) int {
	abs, err := filepath.Abs(path)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	var dirs []string
	if _, err := os.Stat(filepath.Join(abs, registry.ManifestName)); err == nil {
		dirs = []string{abs}
	} else {
		manifests, _ := registry.Root{Dir: filepath.Join(abs, registry.ModulesDir)}.Manifests()
		for _, m := range manifests {
			dirs = append(dirs, filepath.Dir(m))
		}
	}
	if len(dirs) == 0 {
		fmt.Fprintf(e.stderr, "rigz: %s is not a module (no %s) and holds none (no %s/<id>/%s).\n", abs, registry.ManifestName, registry.ModulesDir, registry.ManifestName)
		return exit.Usage
	}
	// A module below the modules of rigz itself is one of rigz; every other is of an overlay.
	own := filepath.Join(s.dir, registry.ModulesDir) + string(filepath.Separator)
	failed := 0
	// leftOut prints a part that did not run, and counts it as a fault with strict.
	leftOut := func(part, why string) {
		if strict {
			failed++
			fmt.Fprintf(e.stdout, "  ❌  %s left out: %s (--strict)\n", part, why)
			return
		}
		fmt.Fprintf(e.stdout, "  ⏭  %s left out: %s\n", part, why)
	}
	var scripts []string
	noZsh := false
	for _, dir := range dirs {
		problems := module.Verify(dir, !strings.HasPrefix(dir+string(filepath.Separator), own))
		init := filepath.Join(dir, "shell", "init.zsh")
		if _, err := os.Stat(init); err == nil {
			if err := e.runQuiet("zsh", "-n", init); errors.Is(err, errNoProgram) {
				noZsh = true
			} else if err != nil {
				problems = append(problems, "shell/init.zsh does not parse (zsh -n)")
			}
		}
		scripts = append(scripts, module.ShellFiles(dir)...)
		if len(problems) == 0 {
			fmt.Fprintf(e.stdout, "  ✅  %s\n", termtext.Line(filepath.Base(dir)))
			continue
		}
		failed++
		fmt.Fprintf(e.stdout, "  ❌  %s\n", termtext.Line(filepath.Base(dir)))
		for _, p := range problems {
			fmt.Fprintf(e.stdout, "      %s\n", termtext.Line(p))
		}
	}
	if noZsh {
		leftOut("the parse of shell/init.zsh", "zsh is not on PATH")
	}
	// The lints are scripts of rigz; they read the scripts of the module and run none.
	bash, err := e.findBash()
	if err != nil && len(scripts) > 0 {
		leftOut("the lints of the scripts", "rigz finds no bash 5")
	}
	if err == nil && len(scripts) > 0 {
		core, _ := module.Find(s.modules, registry.CoreGroup)
		for _, lint := range []struct{ name, program, file string }{
			{"idiom lint", "jq", "lint-idioms.sh"},
			{"ShellCheck", "shellcheck", "lint-shell.sh"},
		} {
			if _, err := e.lookPath(lint.program); err != nil {
				leftOut(lint.name, lint.program+" is not on PATH")
				continue
			}
			argv := []string{bash, filepath.Join(s.dir, "lib", "lint", lint.file)}
			if abs != s.dir {
				// For rigz itself the lint takes every script of the checkout:
				// a module of rigz reads variables that lib/ sets.
				argv = append(argv, scripts...)
			}
			code, err := e.runAttached(argv, s.scriptEnv(e, core))
			if err != nil || code != 0 {
				failed++
				fmt.Fprintf(e.stdout, "  ❌  %s found faults\n", lint.name)
				continue
			}
			fmt.Fprintf(e.stdout, "  ✅  %s\n", lint.name)
		}
	}
	if failed > 0 {
		fmt.Fprintf(e.stdout, "\n%d check(s) failed.\n", failed)
		return exit.Failed
	}
	fmt.Fprintf(e.stdout, "\n%d module(s) in order.\n", len(dirs))
	return exit.OK
}

// moduleTest runs the tests of one module of an overlay, or of every module
// below a folder with modules/: each file tests/test-*.sh, and
// tests/test-*.<system>.sh on that system. A test gets a temporary home folder
// whose configuration has the overlay in use, as "rigz overlay add --dev"
// leaves it, so a test can call a command of the overlay through rigz. Nothing
// of the person is read or written: the registration is in the temporary folder.
func moduleTest(e env, s *session, path string) int {
	abs, err := filepath.Abs(path)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	// The folder of the overlay, and the modules to test.
	overlayDir := abs
	var dirs []string
	if _, err := os.Stat(filepath.Join(abs, registry.ManifestName)); err == nil {
		if filepath.Base(filepath.Dir(abs)) != registry.ModulesDir {
			fmt.Fprintf(e.stderr, "rigz: %s is not below a folder %s: a test needs the overlay that holds the module.\n", abs, registry.ModulesDir)
			return exit.Usage
		}
		overlayDir = filepath.Dir(filepath.Dir(abs))
		dirs = []string{abs}
	} else {
		manifests, _ := registry.Root{Dir: filepath.Join(abs, registry.ModulesDir)}.Manifests()
		for _, m := range manifests {
			dirs = append(dirs, filepath.Dir(m))
		}
	}
	if len(dirs) == 0 {
		fmt.Fprintf(e.stderr, "rigz: %s is not a module (no %s) and holds none (no %s/<id>/%s).\n", abs, registry.ManifestName, registry.ModulesDir, registry.ManifestName)
		return exit.Usage
	}
	if overlayDir == s.dir {
		fmt.Fprint(e.stderr, "rigz: the tests of rigz itself run with: just sh-test\n")
		return exit.Usage
	}
	bash, err := e.findBash()
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	name := strings.ToLower(filepath.Base(overlayDir))
	if !overlay.ValidName(name) {
		name = "overlay"
	}
	entry := overlay.Entry{Name: name, Path: overlayDir, Origin: overlayDir, Dev: true}
	_, modules, _, err := loadModules(s.dir, s.system, s.host, nil, []overlayState{{Entry: entry}})
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	var enabled []string
	for _, m := range modules {
		if m.Enabled {
			enabled = append(enabled, m.ID)
		}
	}

	ran, failed := 0, 0
	for _, dir := range dirs {
		id := filepath.Base(dir)
		m, ok := module.Find(modules, id)
		if !ok || m.Dir != dir {
			m = module.Module{ID: id, Dir: dir, Source: name}
		}
		files, _ := filepath.Glob(filepath.Join(dir, "tests", "test-*.sh"))
		for _, file := range files {
			base := filepath.Base(file)
			// test-<topic>.<system>.sh is for one system.
			if parts := strings.Split(strings.TrimSuffix(base, ".sh"), "."); len(parts) > 1 {
				if system := parts[len(parts)-1]; (system == "macos" || system == "linux") && system != s.system {
					fmt.Fprintf(e.stdout, "  ⏭  %s/tests/%s left out: it is for %s\n", id, base, system)
					continue
				}
			}
			ran++
			fmt.Fprintf(e.stdout, "== %s/tests/%s\n", id, base)
			code, err := runOneTest(e, s, bash, file, m, entry, modules, enabled)
			switch {
			case err != nil:
				failed++
				fmt.Fprintf(e.stdout, "  ❌  %s/tests/%s did not run: %v\n", id, base, err)
			case code != 0:
				failed++
				fmt.Fprintf(e.stdout, "  ❌  %s/tests/%s ended with %d\n", id, base, code)
			default:
				fmt.Fprintf(e.stdout, "  ✅  %s/tests/%s\n", id, base)
			}
		}
	}
	switch {
	case ran == 0:
		fmt.Fprintf(e.stdout, "No test to run (a test is %s/<id>/tests/test-<topic>.sh).\n", registry.ModulesDir)
		return exit.OK
	case failed > 0:
		fmt.Fprintf(e.stdout, "\n%d of %d test(s) failed.\n", failed, ran)
		return exit.Failed
	}
	fmt.Fprintf(e.stdout, "\n%d test(s) passed.\n", ran)
	return exit.OK
}

// runOneTest runs one test file in a temporary home folder and removes the
// folder. The folder holds the configuration with the overlay in use, an empty
// state, a place for the command names, and rigz on PATH.
func runOneTest(e env, s *session, bash, file string, m module.Module, entry overlay.Entry, modules []module.Module, enabled []string) (int, error) {
	tmp, err := os.MkdirTemp("", "rigz-test-")
	if err != nil {
		return 0, err
	}
	defer os.RemoveAll(tmp)
	// The temporary folder of macOS is below a link; a path with a link in it
	// would not compare equal to the same path that a program resolved.
	if real, err := filepath.EvalSymlinks(tmp); err == nil {
		tmp = real
	}
	home, cfg, state, bin := filepath.Join(tmp, "home"), filepath.Join(tmp, "config"), filepath.Join(tmp, "state"), filepath.Join(tmp, "bin")
	for _, dir := range []string{home, filepath.Join(cfg, "rigz"), filepath.Join(state, "rigz"), bin, filepath.Join(tmp, "cache"), filepath.Join(tmp, "shims")} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return 0, err
		}
	}
	if err := overlay.Save(filepath.Join(cfg, "rigz"), overlay.File{Schema: overlay.Schema, Overlays: []overlay.Entry{entry}}); err != nil {
		return 0, err
	}
	if err := os.Symlink(e.self, filepath.Join(bin, "rigz")); err != nil {
		return 0, err
	}
	// The rigz that a test calls runs the same modules as this one. Those of the
	// binary are unpacked already: the temporary state links to them, so that
	// each call does not unpack them again, and RIGZ_ROOT names them below the
	// temporary state, where rigz takes them as its own copy.
	root := s.dir
	if s.from == fromBinary {
		link := filepath.Join(state, "rigz", coreroot.RootDir)
		if err := os.Symlink(filepath.Dir(s.dir), link); err != nil {
			return 0, err
		}
		root = filepath.Join(link, filepath.Base(s.dir))
	}
	environ := engine.ScriptEnv(e.environ(), root, e.self, m, filepath.Join(state, "rigz", "modules", m.ID), enabled)
	environ = append(environ, engine.ModuleVars(modules)...)
	environ = append(environ,
		"HOME="+home,
		"XDG_CONFIG_HOME="+cfg,
		"XDG_STATE_HOME="+state,
		"XDG_CACHE_HOME="+filepath.Join(tmp, "cache"),
		"JUSTZ_SHIM_DIR="+filepath.Join(tmp, "shims"),
		"JUSTZ_CONFIG_DIR="+filepath.Join(tmp, "justz"),
		"RIGZ_NONINTERACTIVE=1",
		// The working directory is the folder of the module, under the name that RIGZ_MODULE_DIR has.
		"PWD="+m.Dir,
		"PATH="+bin+string(os.PathListSeparator)+e.getenv("PATH"),
	)
	if err := e.chdir(m.Dir); err != nil {
		return 0, err
	}
	return e.runAttached([]string{bash, file}, environ)
}
