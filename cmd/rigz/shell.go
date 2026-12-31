package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/igorlino/rigz/internal/config"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/platform"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

// shellFile is one file of shell code and the id of the module that owns it.
type shellFile struct {
	id, path string
	// overlay says that the file is in the folder of an overlay.
	overlay bool
}

// shellFiles lists the shell code of the roots: the file shell/init.zsh of
// every module that has one, the core module first, the others of rigz by id,
// then those of the overlays (docs/design.md, "Shell surface").
func shellFiles(roots []registry.Root) []shellFile {
	var files []shellFile
	for _, root := range roots {
		paths, _ := filepath.Glob(filepath.Join(root.Dir, "*", "shell", "init.zsh"))
		sort.Strings(paths)
		for _, path := range paths {
			id := filepath.Base(filepath.Dir(filepath.Dir(path)))
			if id == registry.CoreGroup && root.Source == registry.CoreSource {
				files = append([]shellFile{{id: id, path: path}}, files...)
				continue
			}
			files = append(files, shellFile{id: id, path: path, overlay: root.Source != registry.CoreSource})
		}
	}
	return files
}

// shellQuote quotes a value for zsh, so that a path with a space or a quote
// cannot become code in the startup of every shell.
func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// runShell handles "rigz shell init zsh [--time]" and "rigz shell init bash".
func runShell(args []string, e env) int {
	const usageLine = "Usage: rigz shell init zsh [--time]\n       rigz shell init bash\n"
	if len(args) < 2 || args[0] != "init" {
		fmt.Fprint(e.stderr, "rigz: shell has one command, init.\n"+usageLine)
		return exit.Usage
	}
	if args[1] == "bash" {
		return shellInitBash(args[2:], e, usageLine)
	}
	if args[1] != "zsh" {
		fmt.Fprintf(e.stderr, "rigz: shell init knows zsh and bash, not %q.\n%s", args[1], usageLine)
		return exit.Usage
	}
	timed := false
	for _, a := range args[2:] {
		if a != "--time" {
			fmt.Fprintf(e.stderr, "rigz: unknown flag %q\n%s", a, usageLine)
			return exit.Usage
		}
		timed = true
	}
	dir, _, _, err := root(e)
	if err != nil {
		// The output is evaluated at the start of every shell: on an error it
		// must be empty, and the reason goes to the terminal.
		fmt.Fprintf(e.stderr, "rigz: %v, so rigz adds nothing to this shell.\n", err)
		return exit.Refused
	}
	skip := strings.Fields(strings.ReplaceAll(e.getenv("RIGZ_SHELL_SKIP"), ",", " "))
	roots, disabled := shellModules(e, dir)
	if !timed {
		fmt.Fprint(e.stdout, "# rigz shell init: one guarded line per file, so that one broken file cannot stop the shell.\n")
	}
	for _, f := range shellFiles(roots) {
		if disabled[f.path] {
			// The shell gets the code of the enabled modules only.
			continue
		}
		if _, isModule := disabled[f.path]; f.overlay && !isModule {
			// A folder of an overlay without a manifest is no module: the screen
			// that approves the overlay never showed it, so its code is not run.
			continue
		}
		// The id is the name of a folder, and this output is evaluated.
		f.id = termtext.Line(f.id)
		switch reason := leftOut(e, f, skip); {
		case timed && reason != "":
			fmt.Fprintf(e.stdout, "%-12s left out: %s\n", f.id, reason)
		case timed:
			start := time.Now()
			err := e.runQuiet("zsh", "-f", "-c", `source "$1"`, "zsh", f.path)
			took := time.Since(start).Milliseconds()
			if err != nil {
				fmt.Fprintf(e.stdout, "%-12s failed after %d ms: %v\n", f.id, took, err)
			} else {
				fmt.Fprintf(e.stdout, "%-12s %d ms\n", f.id, took)
			}
		case reason != "":
			fmt.Fprintf(e.stdout, "# rigz: %s left out: %s\n", f.id, reason)
		default:
			q := shellQuote(f.path)
			fmt.Fprintf(e.stdout, "[[ -r %s ]] && source %s\n", q, q)
		}
	}
	// The completion of rigz: a file of rigz in its state folder, so that the
	// output stays one guarded line a file. It needs compdef, so it does nothing
	// in a shell that has not run compinit before the block.
	if state, err := stateDir(e.getenv); err == nil && !timed {
		path := filepath.Join(state, "completion", "rigz.zsh")
		if os.MkdirAll(filepath.Dir(path), 0o755) == nil && writeIfChanged(path, []byte(completionCode(e))) == nil {
			q := shellQuote(path)
			fmt.Fprintf(e.stdout, "[[ -r %s ]] && (( $+functions[compdef] )) && source %s\n", q, q)
		}
	}
	// The completion of the command names of the overlays. It needs compdef,
	// so it does nothing in a shell that has not run compinit before this line.
	if state, err := stateDir(e.getenv); err == nil && !timed {
		if path := completionFile(state); fileExists(path) {
			q := shellQuote(path)
			fmt.Fprintf(e.stdout, "[[ -r %s ]] && (( $+functions[compdef] )) && source %s\n", q, q)
		}
	}
	return exit.OK
}

// shellInitBash prints what the startup file of bash evaluates: the
// completion of rigz and of the command names of the overlays, and nothing
// else. The shell code of a module is code for zsh (shell/init.zsh), which is
// the shell that rigz sets up; a person who works in bash still gets the
// completion. rigz writes no line to a startup file of bash: the person adds
// the line.
func shellInitBash(flags []string, e env, usageLine string) int {
	if len(flags) > 0 {
		fmt.Fprintf(e.stderr, "rigz: shell init bash takes no flag, not %q: bash gets the completion only, and --time is about the shell code of the modules, which is for zsh.\n%s", flags[0], usageLine)
		return exit.Usage
	}
	state, err := stateDir(e.getenv)
	if err != nil {
		// The output is evaluated at the start of every shell: on an error it
		// must be empty, and the reason goes to the terminal.
		fmt.Fprintf(e.stderr, "rigz: %v, so rigz adds nothing to this shell.\n", err)
		return exit.Refused
	}
	fmt.Fprint(e.stdout, "# rigz shell init bash: the completion of rigz and of the command names of the overlays. The shell code of the modules is for zsh.\n")
	path := filepath.Join(state, "completion", "rigz.bash")
	if os.MkdirAll(filepath.Dir(path), 0o755) == nil && writeIfChanged(path, []byte(completionCodeBash(e))) == nil {
		q := shellQuote(path)
		fmt.Fprintf(e.stdout, "[[ -r %s ]] && source %s\n", q, q)
	}
	// A machine that got its command names from an older rigz has the file
	// for zsh only.
	if len(loadNames(state)) > 0 && !fileExists(completionFileBash(state)) {
		if justz, err := e.lookPath("justz"); err == nil {
			writeCompletion(e, state, justz, true)
		}
	}
	if path := completionFileBash(state); fileExists(path) {
		q := shellQuote(path)
		fmt.Fprintf(e.stdout, "[[ -r %s ]] && source %s\n", q, q)
	}
	return exit.OK
}

// shellModules returns the roots whose shell code the shell may get, and the
// files of the modules that are not enabled. A shell must start when the local
// file or a manifest is broken, so on an error no module of rigz counts as
// disabled and no overlay takes part, and rigz doctor reports the fault.
func shellModules(e env, dir string) ([]registry.Root, map[string]bool) {
	core := []registry.Root{registry.CoreRoot(dir)}
	out := map[string]bool{}
	cfgDir, err := config.Dir(e.getenv)
	if err != nil {
		return core, out
	}
	cfg, err := config.Load(config.Path(cfgDir))
	if err != nil {
		return core, out
	}
	// Every new shell runs this, so it compares names, sizes and times only.
	overlays, err := overlayRoots(cfgDir, false)
	if err != nil {
		overlays = nil
	}
	_, modules, roots, err := loadModules(dir, platform.OS(e.getenv), platform.Host(e.getenv), cfg.Modules.Disabled, overlays)
	if err != nil {
		return core, out
	}
	for _, m := range modules {
		out[filepath.Join(m.Dir, "shell", "init.zsh")] = !m.Enabled
	}
	return roots, out
}

// leftOut says why a file gets no line, or "" when it gets one.
func leftOut(e env, f shellFile, skip []string) string {
	for _, id := range skip {
		if id == f.id {
			return "named in RIGZ_SHELL_SKIP"
		}
	}
	if _, err := os.Stat(f.path); err != nil {
		return "the file is missing"
	}
	// A file that does not parse would print an error in every new shell.
	// Without zsh on this machine nobody evaluates the output, so there is nothing to check.
	if err := e.runQuiet("zsh", "-n", f.path); err != nil && !errors.Is(err, errNoProgram) {
		return "it does not parse (zsh -n); run: rigz doctor"
	}
	return ""
}
