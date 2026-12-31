package main

import (
	"fmt"
	"path/filepath"
	"strings"

	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/gen"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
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
	quiet := e
	quiet.stderr = discard{}
	// The words of a command of the binary are known here, not in a manifest,
	// so they need no justz.
	if shim == "jz" && len(args) >= 2 {
		if _, ok := ownWords[args[0]]; ok {
			if s, _ := open(quiet); s != nil {
				completeBinary(e, s, args)
			}
			return exit.OK
		}
	}
	justz, err := e.lookPath("justz")
	if err != nil {
		return completeOwn(e, first, prefix)
	}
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
	out, code, err := e.runCapture(argv, e.environ())
	if err != nil || code != 0 {
		return completeOwn(e, first, prefix)
	}
	if first {
		// justz also offers the name of a command without its group, which a
		// shim of justz runs and rigz does not. The first word of rigz is a
		// group or a command of the core.
		valid := map[string]bool{}
		for _, name := range s.reg.GroupNames() {
			valid[name] = true
		}
		for _, name := range s.reg.Groups[registry.CoreGroup].CommandNames() {
			valid[name] = true
		}
		for _, c := range gen.OwnCommands() {
			valid[c.Name] = true
		}
		for _, line := range strings.SplitAfter(string(out), "\n") {
			word, _, _ := strings.Cut(strings.TrimRight(line, "\n"), "\t")
			if valid[word] {
				fmt.Fprint(e.stdout, completionLine(line))
			}
		}
		return exit.OK
	}
	for _, line := range strings.SplitAfter(string(out), "\n") {
		fmt.Fprint(e.stdout, completionLine(line))
	}
	// doctor, setup and update take modules and groups after the flags.
	if shim == "jz" && len(args) >= 2 && (args[0] == "doctor" || args[0] == "setup" || args[0] == "update") {
		last := args[len(args)-1]
		if !strings.HasPrefix(last, "-") {
			for _, m := range s.modules {
				offer(e, last, m.ID, "module")
			}
			for _, name := range s.reg.GroupNames() {
				if name != registry.CoreGroup {
					offer(e, last, name, "every module of the group")
				}
			}
		}
	}
	return exit.OK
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

// ownWords are the words after a command of the binary: its commands, or its
// flags.
var ownWords = map[string][][2]string{
	"overlay": {{"add", "show what an overlay brings, ask, and register it"}, {"list", "the overlays, their origin and their state"},
		{"update", "take the content of the origin again"}, {"remove", "run the uninstall hooks of its modules, then forget it"},
		{"names", "write the command name of each overlay that asks for one"}},
	"module": {{"list", "the modules, their state and their hooks"}, {"enable", "load the module again"},
		{"disable", "stop loading the module"}, {"remove", "run its uninstall hook, then disable it"},
		{"check", "check a module, or every module of a folder"}, {"test", "run the tests of a module, or of every module of an overlay"}},
	"pkg":     {{"fetch", "download a pinned file and print its path"}, {"version", "print the pinned version of a download"}, {"list", "the pinned downloads"}},
	"shell":   {{"init", "print what the startup file of zsh or bash evaluates"}},
	"migrate": {{"-n", "print what would be done"}, {"--dry-run", "print what would be done"}, {"-y", "do not ask"}, {"--yes", "do not ask"}, {"-j", "print JSON"}, {"--json", "print JSON"}},
	"help":    {},
}

func offer(e env, prefix, word, desc string) {
	if strings.HasPrefix(word, prefix) {
		fmt.Fprint(e.stdout, completionLine(word+"\t"+desc+"\n"))
	}
}

// completeBinary answers for the words after a command of the binary: its
// commands, and after one that takes a module or an overlay, their names.
func completeBinary(e env, s *session, args []string) {
	last := args[len(args)-1]
	if len(args) == 2 {
		for _, w := range ownWords[args[0]] {
			offer(e, last, w[0], w[1])
		}
		return
	}
	if len(args) != 3 {
		return
	}
	switch {
	case args[0] == "module" && (args[1] == "enable" || args[1] == "disable" || args[1] == "remove"):
		for _, m := range s.modules {
			offer(e, last, m.ID, "module")
		}
	case args[0] == "overlay" && (args[1] == "update" || args[1] == "remove"):
		for _, o := range s.overlays {
			offer(e, last, o.Name, "overlay")
		}
	case args[0] == "shell" && args[1] == "init":
		offer(e, last, "zsh", "the shell code of the modules and the completion")
		offer(e, last, "bash", "the completion only")
	case args[0] == "overlay" && args[1] == "add", args[0] == "module" && (args[1] == "check" || args[1] == "test"):
		fmt.Fprintln(e.stdout, ":files")
	}
}

type discard struct{}

func (discard) Write(p []byte) (int, error) { return len(p), nil }

// completionNames are the programs that the completion of rigz serves: rigz,
// and the old names where they are scripts of rigz.
func completionNames(e env) []string {
	names := []string{"rigz"}
	if state, err := stateDir(e.getenv); err == nil {
		dir := migratePlaces(e, state).ShimDir
		for _, name := range []string{"tz", "tzh"} {
			if rigzShim(filepath.Join(dir, name)) {
				names = append(names, name)
			}
		}
	}
	return names
}

// completionCodeBash is the completion of bash for the same names. "rigz
// shell init bash" writes it to a file and sources it. It runs in the bash
// 3.2 of macOS too, so it has no mapfile, and compopt may be absent.
func completionCodeBash(e env) string {
	return `# Written by rigz shell init bash; do not edit.
_rigz_complete() {
  local out line f files=0 mode=''
  [[ ${COMP_WORDS[0]##*/} == tzh ]] && mode=--help
  out=$(rigz __complete $mode -- "${COMP_WORDS[@]:1:COMP_CWORD}" 2>/dev/null)
  COMPREPLY=()
  while IFS= read -r line; do
    [[ -z $line ]] && continue
    if [[ $line == ':files' ]]; then
      files=1
      continue
    fi
    COMPREPLY+=("${line%%$'\t'*}")
  done <<<"$out"
  if (( files )); then
    compopt -o filenames 2>/dev/null
    while IFS= read -r f; do COMPREPLY+=("$f"); done < <(compgen -f -- "${COMP_WORDS[COMP_CWORD]}")
  fi
  return 0
}
complete -F _rigz_complete ` + strings.Join(completionNames(e), " ") + `
`
}

// completionCode is the completion of zsh for rigz and for the old names that
// are shims of rigz. "rigz shell init zsh" writes it to a file and sources it
// where compdef exists.
func completionCode(e env) string {
	names := completionNames(e)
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

// completionLine is one offer for the shell, "<word><tab><description>": the
// description of a command of an overlay is not text of rigz, and the menu of
// the shell prints it on the terminal.
func completionLine(line string) string {
	body, end := strings.TrimSuffix(line, "\n"), ""
	if body != line {
		end = "\n"
	}
	if body == "" {
		return line
	}
	word, desc, tab := strings.Cut(body, "\t")
	if !tab {
		return termtext.Line(word) + end
	}
	return termtext.Line(word) + "\t" + termtext.Line(desc) + end
}
