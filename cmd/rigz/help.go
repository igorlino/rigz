package main

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"

	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/gen"
	"github.com/igorlino/rigz/internal/registry"
)

// runHelp handles "rigz help [group] [command] [flags]". The help is the work
// of justz: rigz writes a justfile and one command registry from the manifests
// (internal/gen) and starts justz in that folder. A machine without justz gets
// the short list, or the usage of the one command it asked for.
func runHelp(args []string, e env) int {
	justz, lookErr := e.lookPath("justz")
	if lookErr != nil {
		return helpWithoutJustz(args, e)
	}
	s, code := open(e)
	if s == nil {
		return code
	}
	// A command name of an overlay shows the same commands from files of its
	// own: the help is what a person runs after a change, so they follow here.
	refreshNames(s)
	dir, reg, system := s.dir, s.reg, s.system
	// The generated files hold the commands of this system only, so justz would
	// not know a command of the other one. rigz knows it and says where it runs.
	if words := plainWords(args); len(words) == 2 {
		if cmd, ok := reg.Groups[words[0]].Commands[words[1]]; ok {
			if _, here := cmd.On(system); !here {
				fmt.Fprintf(e.stderr, "rigz: %s %s runs on %s only, and this system is %s.\n", words[0], words[1], strings.Join(cmd.Only(), " and "), system)
				return exit.Usage
			}
		}
	}
	state, err := stateDir(e.getenv)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Refused
	}
	// The help has the commands of the overlay modules that rigz loads.
	skip := map[string]bool{}
	for _, m := range s.modules {
		if m.Source != registry.CoreSource && !m.Enabled {
			skip[m.Dir] = true
		}
	}
	project, err := gen.Ensure(dir, state, system, s.roots[1:], skip)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: cannot write the help files: %v\n", err)
		return exit.Failed
	}
	// The recipes that the justfile of an overlay imports are kept in step
	// here: the help is what a person runs after a change. A failure is not
	// one of the help.
	_, _ = gen.EnsureImport(dir, state, system, s.roots[1:], skip)
	// justz finds the project from the working directory, and the help does not depend on it.
	if err := e.chdir(project); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	// The help as JSON also names the command names of the overlays: each is
	// rigz under another name.
	if named := namedCommands(state); len(named) > 0 && (slices.Contains(args, "-j") || slices.Contains(args, "--json")) {
		out, code, err := e.runCapture(append([]string{justz, "help"}, args...), e.environ())
		if err != nil {
			fmt.Fprintf(e.stderr, "rigz: cannot run %s: %v\n", justz, err)
			return exit.Failed
		}
		var doc map[string]json.RawMessage
		if json.Unmarshal(out, &doc) == nil {
			if extra, err := json.Marshal(named); err == nil {
				doc["names"] = extra
				if merged, err := json.MarshalIndent(doc, "", "  "); err == nil {
					out = append(merged, '\n')
				}
			}
		}
		_, _ = e.stdout.Write(out)
		return code
	}
	argv := append([]string{justz, "help"}, args...)
	if err := e.exec(justz, argv, e.environ()); err != nil {
		fmt.Fprintf(e.stderr, "rigz: cannot run %s: %v\n", justz, err)
	}
	return exit.Failed
}

// helpWithoutJustz answers from what rigz knows itself.
func helpWithoutJustz(args []string, e env) int {
	words := plainWords(args)
	const install = "brew trust --formula igorlino/tap/justz && brew install igorlino/tap/justz"
	if len(words) == 0 {
		code := printHelp(e)
		fmt.Fprintf(e.stdout, "\nExamples and the help of one command need justz, which is not on PATH:\n  %s\n", install)
		return code
	}
	fmt.Fprintf(e.stderr, "rigz: the full help needs justz, which is not on PATH. Install it: %s\n", install)
	// The usage of the command itself, or the list of the group.
	return dispatch(append(words, "-h"), e)
}

// plainWords returns the arguments that are not flags.
func plainWords(args []string) []string {
	var words []string
	for _, a := range args {
		if !strings.HasPrefix(a, "-") {
			words = append(words, a)
		}
	}
	return words
}
