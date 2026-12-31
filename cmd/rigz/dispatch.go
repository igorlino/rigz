package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/igorlino/rigz/internal/bashfind"
	"github.com/igorlino/rigz/internal/coreroot"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/platform"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

// errNoRoot means that RIGZ_ROOT is not set and this binary holds no module.
// A released binary always holds them, so only a test sees this.
var errNoRoot = errors.New("RIGZ_ROOT is not set, and this binary holds no module")

// libDir is where the shared shell code is, below the root. Scripts get it as
// RIGZ_LIB and never compute it, so the folder can move without a change in them.
var libDir = "lib"

// source is where the root comes from.
type source int

const (
	// fromBinary is the folder that rigz unpacked from itself.
	fromBinary source = iota
	// fromCheckout is the folder that RIGZ_ROOT names.
	fromCheckout
)

// stateDir is where rigz keeps what it writes for itself: ~/.local/state/rigz,
// or the place that XDG_STATE_HOME moves it to.
func stateDir(getenv func(string) string) (string, error) {
	if dir := getenv("XDG_STATE_HOME"); filepath.IsAbs(dir) {
		return filepath.Join(dir, "rigz"), nil
	}
	home := getenv("HOME")
	if !filepath.IsAbs(home) {
		return "", errors.New("HOME is not set, so rigz has no place for its modules")
	}
	return filepath.Join(home, ".local", "state", "rigz"), nil
}

// root returns the folder that holds the modules, its registry, and where the
// folder comes from. Without RIGZ_ROOT that is the copy of the files of the
// binary in the state directory, which is checked against the binary first.
func root(e env) (string, *registry.Registry, source, error) {
	from := fromCheckout
	dir := e.getenv("RIGZ_ROOT")
	if dir != "" && e.core != nil {
		// A script that calls rigz passes on the RIGZ_ROOT that rigz gave it. When
		// that is the copy of the binary, it is no checkout: rigz checks the copy again.
		if state, err := stateDir(e.getenv); err == nil {
			if abs, err := filepath.Abs(dir); err == nil && strings.HasPrefix(abs, filepath.Join(state, coreroot.RootDir)+string(filepath.Separator)) {
				dir = ""
			}
		}
	}
	if dir == "" {
		if e.core == nil {
			return "", nil, from, errNoRoot
		}
		from = fromBinary
		state, err := stateDir(e.getenv)
		if err != nil {
			return "", nil, from, err
		}
		var notes []string
		dir, notes, err = coreroot.Ensure(e.core, state, currentVersion(), e.now())
		if err != nil {
			return "", nil, from, fmt.Errorf("cannot unpack the modules to %s: %w", state, err)
		}
		for _, note := range notes {
			fmt.Fprintf(e.stderr, "rigz: %s\n", note)
		}
	}
	dir, err := filepath.Abs(dir)
	if err != nil {
		return "", nil, from, err
	}
	reg, err := registry.Load(dir)
	if err != nil {
		if from == fromCheckout {
			return "", nil, from, fmt.Errorf("RIGZ_ROOT is not a checkout of rigz: %w", err)
		}
		return "", nil, from, err
	}
	return dir, reg, from, nil
}

// printHelp prints the usage, and the commands when the root is known.
// Help must work on a machine that is not set up, so a missing root is no error here.
func printHelp(e env) int {
	fmt.Fprint(e.stdout, usage)
	if _, _, _, err := root(e); err != nil {
		return exit.OK
	}
	// The commands of the overlays are listed too. A fault in the local files
	// must not take the usage away, so its message is dropped here.
	quiet := e
	quiet.stderr = io.Discard
	s, _ := open(quiet)
	if s == nil {
		return exit.OK
	}
	reg, system := s.reg, s.system
	fmt.Fprint(e.stdout, "\nCommands:\n")
	printCommands(e, reg.Groups[registry.CoreGroup], system)
	fmt.Fprint(e.stdout, "\nGroups:\n")
	for _, name := range reg.GroupNames() {
		fmt.Fprintf(e.stdout, "  %-10s %s\n", termtext.Line(name), termtext.Line(reg.Groups[name].Title))
	}
	return exit.OK
}

// printCommands lists the commands that exist on the system.
func printCommands(e env, group registry.Group, system string) {
	for _, name := range group.CommandNames() {
		if entry, ok := group.Commands[name].On(system); ok {
			// A group, a command and its texts can be those of an overlay.
			fmt.Fprintf(e.stdout, "  %-12s %s\n", termtext.Line(name), termtext.Line(entry.Desc))
		}
	}
}

// dispatch runs a command of the registry: "<command>" of the core group, or
// "<group> <command>".
func dispatch(args []string, e env) int {
	s, code := open(e)
	if s == nil {
		return code
	}
	s.notice(e)
	refreshNames(s)
	reg, system := s.reg, s.system

	if cmd, ok := reg.Groups[registry.CoreGroup].Commands[args[0]]; ok {
		if run, ok := builtins[args[0]]; ok && cmd.Builtin {
			return run(args[1:], e)
		}
		return runScript(e, s, registry.CoreGroup, args[0], cmd, args[1:])
	}
	group, ok := reg.Groups[args[0]]
	if !ok || args[0] == registry.CoreGroup {
		fmt.Fprintf(e.stderr, "rigz: unknown command %q\nRun 'rigz --help' for the usage.\n", args[0])
		return exit.Usage
	}
	if len(args) == 1 || args[1] == "-h" || args[1] == "--help" {
		// The page of the group is that of the help, when justz can make it:
		// one presentation for every list of commands. The plain list below is
		// for a machine without justz.
		if _, err := e.lookPath("justz"); err == nil {
			quiet := e
			quiet.stderr = io.Discard
			if runHelp([]string{args[0]}, quiet) == exit.OK {
				return exit.OK
			}
		}
		fmt.Fprintf(e.stdout, "%s\n%s\n\nUsage:\n  rigz %s <command> [flags]\n\nCommands:\n", termtext.Line(group.Title), termtext.Text(group.Desc), termtext.Line(args[0]))
		printCommands(e, group, system)
		return exit.OK
	}
	cmd, ok := group.Commands[args[1]]
	if !ok {
		fmt.Fprintf(e.stderr, "rigz: unknown command %q in group %q\nRun 'rigz %s' for its commands.\n", args[1], args[0], args[0])
		return exit.Usage
	}
	if _, ok := appsCommands[args[1]]; ok && cmd.Builtin && args[0] == appsGroup {
		if _, code := allowed(e, s, args[0]+" "+args[1], cmd); code != exit.OK {
			return code
		}
		return runApps(s, args[1], args[2:], e)
	}
	return runScript(e, s, args[0], args[1], cmd, args[2:])
}

// appsGroup is the group whose commands the binary runs itself (apps.go).
const appsGroup = "apps"

// allowed finds the module of a command, and refuses a command of another
// system or of a disabled module.
func allowed(e env, s *session, label string, cmd registry.Command) (module.Module, int) {
	if _, ok := cmd.On(s.system); !ok {
		fmt.Fprintf(e.stderr, "rigz: %s runs on %s only, and this system is %s.\n", label, strings.Join(cmd.Only(), " and "), s.system)
		return module.Module{}, exit.Usage
	}
	if need := platform.Lacks(cmd.Host, s.host); need != "" {
		fmt.Fprintf(e.stderr, "rigz: %s %s.\n", label, platform.HostReason(need))
		return module.Module{}, exit.Refused
	}
	m, _ := module.Find(s.modules, cmd.Module)
	if !m.Enabled {
		fmt.Fprintf(e.stderr, "rigz: %s is a command of the module %s, which is disabled: %s\n", label, m.ID, m.Reason)
		return module.Module{}, exit.Usage
	}
	return m, exit.OK
}

// builtins are the commands of the core group that the binary runs itself
// (the commands of the apps group are in apps.go):
// they call the hooks of the modules (docs/design.md, "Hook contract"). The
// manifest marks such a command with "builtin", and it has no entry script.
var builtins = map[string]func(args []string, e env) int{
	"setup":  runSetup,
	"doctor": runDoctor,
	"update": runUpdate,
}

// runScript replaces this process with the script of the command, under a bash
// that the scripts can run on. The exit code of the script is that of rigz.
func runScript(e env, s *session, group, name string, cmd registry.Command, args []string) int {
	label := group + " " + name
	if group == registry.CoreGroup {
		label = name
	}
	m, code := allowed(e, s, label, cmd)
	if code != exit.OK {
		return code
	}
	script := registry.Script(name, cmd)
	if _, err := os.Stat(script); err != nil {
		fmt.Fprintf(e.stderr, "rigz: the script of %s is missing: %v\n", label, err)
		return exit.Failed
	}
	bash, err := e.findBash()
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: the scripts need bash %d, and this machine has none.\nInstall it: brew install bash\n", bashfind.MinMajor)
		return exit.Refused
	}
	argv := append([]string{bash, script}, args...)
	if err := e.exec(bash, argv, s.scriptEnv(e, m)); err != nil {
		fmt.Fprintf(e.stderr, "rigz: cannot run %s: %v\n", script, err)
	}
	return exit.Failed
}
