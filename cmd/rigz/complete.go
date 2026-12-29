package main

import (
	"fmt"
	"path/filepath"
	"strings"

	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/gen"
	"github.com/igorlino/rigz/internal/registry"
)

// runComplete handles "rigz __complete [--help] -- <words>": what can come
// next on a command line of rigz, one "value<TAB>description" a line, as justz
// prints it. The completion of the shell calls it; nobody types it.
//
// The answer is that of justz on the files that the help uses, so the
// completion knows every group, command and flag of the modules, with those
// of the overlays. Whatever goes wrong, it prints nothing: a completion never
// fills the terminal with an error.
func runComplete(args []string, e env) int {
	shim := "jz"
	if len(args) > 0 && args[0] == "--help" {
		shim, args = "jzh", args[1:]
	}
	if len(args) > 0 && args[0] == "--" {
		args = args[1:]
	}
	// "rigz help <words>" completes as the help of one command does.
	if shim == "jz" && len(args) > 1 && args[0] == "help" {
		shim, args = "jzh", args[1:]
	}
	first := shim == "jz" && len(args) <= 1
	prefix := ""
	if len(args) == 1 {
		prefix = args[0]
	}
	justz, err := e.lookPath("justz")
	if err != nil {
		return completeOwn(e, first, prefix)
	}
	quiet := e
	quiet.stderr = discard{}
	s, _ := open(quiet)
	if s == nil {
		return exit.OK
	}
	state, err := stateDir(e.getenv)
	if err != nil {
		return exit.OK
	}
	skip := map[string]bool{}
	for _, m := range s.modules {
		if m.Source != registry.CoreSource && !m.Enabled {
			skip[m.Dir] = true
		}
	}
	project, err := gen.Ensure(s.dir, state, s.system, s.roots[1:], skip)
	if err != nil || e.chdir(project) != nil {
		return exit.OK
	}
	argv := append([]string{justz, "__complete", "--shim", shim, "--"}, args...)
	if out, code, err := e.runCapture(argv, e.environ()); err == nil && code == 0 {
		// The generated files hold the commands of the binary too.
		_, _ = e.stdout.Write(out)
		return exit.OK
	}
	return completeOwn(e, first, prefix)
}

// completeOwn lists the commands that the binary runs without a manifest, for
// the first word, when justz gives no answer.
func completeOwn(e env, first bool, prefix string) int {
	if !first {
		return exit.OK
	}
	for _, c := range gen.OwnCommands() {
		if strings.HasPrefix(c.Name, prefix) {
			fmt.Fprintf(e.stdout, "%s\t%s\n", c.Name, c.Desc)
		}
	}
	return exit.OK
}

type discard struct{}

func (discard) Write(p []byte) (int, error) { return len(p), nil }

// completionCode is the completion of zsh for rigz and for the old names that
// are shims of rigz. "rigz shell init zsh" writes it to a file and sources it
// where compdef exists.
func completionCode(e env) string {
	names := []string{"rigz"}
	if state, err := stateDir(e.getenv); err == nil {
		dir := migratePlaces(e, state).ShimDir
		for _, name := range []string{"tz", "tzh"} {
			if rigzShim(filepath.Join(dir, name)) {
				names = append(names, name)
			}
		}
	}
	return `# Written by rigz shell init zsh; do not edit.
if (( $+functions[compdef] )); then
  _rigz_complete() {
    local -a lines cands mode
    local l v d files=0
    [[ ${words[1]:t} == tzh ]] && mode=(--help)
    lines=("${(@f)$(rigz __complete $mode -- "${(@)words[2,CURRENT]}" 2>/dev/null)}")
    if [[ ${lines[1]} == ':files' ]]; then
      files=1
      lines=("${(@)lines[2,-1]}")
    fi
    for l in "${lines[@]}"; do
      [[ -z $l ]] && continue
      v=${l%%$'\t'*}
      d=''
      [[ $l == *$'\t'* ]] && d=${l#*$'\t'}
      cands+=("${v//:/\\:}:$d")
    done
    (( ${#cands} )) && _describe -t commands 'rigz' cands
    (( files )) && _files
    return 0
  }
  compdef _rigz_complete ` + strings.Join(names, " ") + `
fi
`
}
