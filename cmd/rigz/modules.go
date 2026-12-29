package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/igorlino/rigz/internal/config"
	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/registry"
)

const moduleUsage = `Usage:
  rigz module list [-j]            the modules, their state and their hooks
  rigz module enable <id>          load the module again
  rigz module disable <id> [-y]    stop loading the module; change nothing that is installed
  rigz module remove <id> [-y] [-n]
                                   run the uninstall hook of the module, then disable it
  rigz module check <folder>       check a module, or every module of an overlay or a checkout:
                                   the manifest, the scripts, the data and the lint of the shell code

Flags:
  -j, --json     Print JSON
  -y, --yes      Answer yes to the confirmation
  -n, --dry-run  remove: print what would change; change nothing
  -h, --help     Print this help

A module is disabled in the local file, ~/.config/rigz/config.json.
`

// runModule handles "rigz module <command>".
func runModule(args []string, e env) int {
	if len(args) == 0 || args[0] == "-h" || args[0] == "--help" {
		fmt.Fprint(e.stdout, moduleUsage)
		return exit.OK
	}
	var words []string
	var asJSON, yes, dryRun bool
	for _, a := range args[1:] {
		switch a {
		case "-j", "--json":
			asJSON = true
		case "-y", "--yes":
			yes = true
		case "-n", "--dry-run":
			dryRun = true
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
	if args[0] == "check" {
		if len(words) != 1 {
			fmt.Fprint(e.stderr, "rigz: module check takes one folder.\n"+moduleUsage)
			return exit.Usage
		}
		return moduleCheck(e, s, words[0])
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
		fmt.Fprintf(e.stdout, "%-16s %-34s %s\n", m.ID, hooks, state)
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
				printResult(r.out, res, true)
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
func moduleCheck(e env, s *session, path string) int {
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
	var scripts []string
	for _, dir := range dirs {
		problems := module.Verify(dir, !strings.HasPrefix(dir+string(filepath.Separator), own))
		init := filepath.Join(dir, "shell", "init.zsh")
		if _, err := os.Stat(init); err == nil {
			if err := e.runQuiet("zsh", "-n", init); err != nil && !errors.Is(err, errNoProgram) {
				problems = append(problems, "shell/init.zsh does not parse (zsh -n)")
			}
		}
		scripts = append(scripts, module.ShellFiles(dir)...)
		if len(problems) == 0 {
			fmt.Fprintf(e.stdout, "  ✅  %s\n", filepath.Base(dir))
			continue
		}
		failed++
		fmt.Fprintf(e.stdout, "  ❌  %s\n", filepath.Base(dir))
		for _, p := range problems {
			fmt.Fprintf(e.stdout, "      %s\n", p)
		}
	}
	// The lints are scripts of rigz; they read the scripts of the module and run none.
	if bash, err := e.findBash(); err == nil && len(scripts) > 0 {
		core, _ := module.Find(s.modules, registry.CoreGroup)
		for _, lint := range []struct{ name, program, file string }{
			{"idiom lint", "jq", "lint-idioms.sh"},
			{"ShellCheck", "shellcheck", "lint-shell.sh"},
		} {
			if _, err := e.lookPath(lint.program); err != nil {
				fmt.Fprintf(e.stdout, "  ⏭  %s left out: %s is not on PATH\n", lint.name, lint.program)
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
		fmt.Fprintf(e.stdout, "\n%d of %d checks failed.\n", failed, len(dirs)+2)
		return exit.Failed
	}
	fmt.Fprintf(e.stdout, "\n%d module(s) in order.\n", len(dirs))
	return exit.OK
}
