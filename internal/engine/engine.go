// Package engine runs the hooks of the modules and reads what each one
// reports. docs/design.md, "Hook contract", is the contract.
package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"

	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/termtext"
)

// Status is what one hook did.
type Status string

// The results of a hook. Skipped is set by the engine alone: a hook that did
// not run because a module it requires failed, or because it has no dry run.
const (
	OK           Status = "ok"
	Changed      Status = "changed"
	Failed       Status = "failed"
	NeedsPerson  Status = "needs-person"
	NeedsRestart Status = "needs-restart"
	Skipped      Status = "skipped"
)

// Schema is the version of the documents that the engine reads and writes.
const Schema = 1

// Result is what one hook of one module did. Its texts are safe to print on a
// terminal: the engine cleans what a hook reported and what it printed.
type Result struct {
	Module  string `json:"module"`
	Hook    string `json:"hook"`
	Status  Status `json:"status"`
	Message string `json:"message"`
	// Fix is the command that repairs the state or runs the hook again.
	Fix string `json:"fix,omitempty"`
	// FixFromHook says that the hook wrote the fix; the engine wrote it when not.
	FixFromHook bool `json:"-"`
	// Details are lines for the summary, such as each package that was upgraded.
	Details []string `json:"details,omitempty"`
	Seconds float64  `json:"seconds"`
	// Marked is the message and the details with the mark around each command,
	// for RunMarks; empty when the hook reported none.
	Marked Marked `json:"-"`
	// Log is what the hook printed, when the engine kept it. Its colors stay.
	Log string `json:"-"`
}

// Marked holds the texts of a hook as it wrote them, cleaned for a terminal.
type Marked struct {
	Message string
	Details []string
}

// runMark is a command in a message or a detail: {{run: rigz update apps}}.
// The hook marks it, so that nobody has to guess where a command starts and ends.
var runMark = regexp.MustCompile(`\{\{run: (.+?\}?)\}\}`)

// RunMarks returns the text with each marked command replaced by show(command).
func RunMarks(text string, show func(string) string) string {
	return runMark.ReplaceAllStringFunc(text, func(m string) string {
		return show(runMark.FindStringSubmatch(m)[1])
	})
}

// Good reports whether the hook left nothing to do for a person.
func (r Result) Good() bool {
	return r.Status == OK || r.Status == Changed
}

// report is the file that a hook writes through lib/hook.sh.
type report struct {
	Schema  int      `json:"schema"`
	Status  Status   `json:"status"`
	Message string   `json:"message"`
	Fix     string   `json:"fix"`
	Details []string `json:"details"`
}

// Runner holds what every hook of one run gets.
type Runner struct {
	// Root is the rigz root, StateDir the state folder of rigz.
	Root, StateDir string
	// Bash runs the hooks; Self is the path of this binary, for a hook that calls rigz.
	Bash, Self string
	// Environ is the environment of rigz.
	Environ []string
	// Enabled lists the ids of the enabled modules, for require_module.
	Enabled []string
	Stdin   io.Reader
	// Log is where the output of a hook goes while it runs. A nil Log keeps the output in the result.
	Log io.Writer
	// DryRun sets RIGZ_DRY_RUN and runs only the hooks that keep that promise.
	DryRun bool
	// Extra holds more variables for the hooks, as NAME=value.
	Extra []string
	// ModuleEnv gives the variables that depend on the module of the hook,
	// such as RIGZ_LISTS; nil when there are none.
	ModuleEnv func(module.Module) []string
}

// Run runs one hook of one module and returns its result. rerun is the command
// that runs the hook again; it is the fix of a failure that names none.
func (r *Runner) Run(m module.Module, hook, rerun string) Result {
	res := Result{Module: m.ID, Hook: hook}
	if r.DryRun && !contains(m.DryRun, hook) {
		res.Status, res.Message = Skipped, "would run, no dry run"
		return res
	}
	stateDir := filepath.Join(r.StateDir, "modules", m.ID)
	if err := os.MkdirAll(stateDir, 0o755); err != nil {
		res.Status, res.Message, res.Fix = Failed, err.Error(), rerun
		return res
	}
	file, err := os.CreateTemp("", "rigz-result-*.json")
	if err != nil {
		res.Status, res.Message, res.Fix = Failed, err.Error(), rerun
		return res
	}
	file.Close()
	defer os.Remove(file.Name())

	ctx := context.Background()
	limit := m.Limit(hook)
	if limit > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, time.Duration(limit)*time.Second)
		defer cancel()
	}
	cmd := exec.CommandContext(ctx, r.Bash, m.HookPath(hook))
	cmd.Env = r.env(m, hook, stateDir, file.Name())
	var kept bytes.Buffer
	if r.Log != nil {
		cmd.Stdout, cmd.Stderr = r.Log, r.Log
	} else {
		cmd.Stdout, cmd.Stderr = &kept, &kept
	}
	if limit > 0 || r.Log == nil {
		// A hook with a time limit gets its own process group, so that the limit stops
		// what the hook started too. Such a group cannot read the terminal, so it gets no input.
		cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
		cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
		cmd.WaitDelay = 2 * time.Second
	} else {
		cmd.Stdin = r.Stdin
	}

	start := time.Now()
	runErr := cmd.Run()
	res.Seconds = float64(time.Since(start).Milliseconds()) / 1000
	res.Log = termtext.Styled(kept.String())

	if ctx.Err() == context.DeadlineExceeded {
		res.Status, res.Fix = Failed, rerun
		res.Message = fmt.Sprintf("stopped after its time limit of %d seconds", limit)
		return res
	}
	code := 0
	var exitErr *exec.ExitError
	switch {
	case runErr == nil:
	case errors.As(runErr, &exitErr):
		code = exitErr.ExitCode()
	default:
		res.Status, res.Message, res.Fix = Failed, runErr.Error(), rerun
		return res
	}
	r.read(&res, file.Name(), code, rerun)
	return res
}

// read sets the result from the report of the hook, or from its exit code when
// it wrote none. What a hook prints is a log and is never read as a result.
func (r *Runner) read(res *Result, path string, code int, rerun string) {
	data, _ := os.ReadFile(path)
	if len(bytes.TrimSpace(data)) > 0 {
		var rep report
		switch err := json.Unmarshal(data, &rep); {
		case err != nil:
			res.Status, res.Message = Failed, "its report is not JSON: "+err.Error()
		case rep.Schema != Schema:
			res.Status, res.Message = Failed, fmt.Sprintf("its report has schema %d, and this rigz reads %d", rep.Schema, Schema)
		case rep.Status != OK && rep.Status != Changed && rep.Status != Failed && rep.Status != NeedsPerson && rep.Status != NeedsRestart:
			res.Status, res.Message = Failed, fmt.Sprintf("it reported the unknown result %q", rep.Status)
		case code != 0 && (rep.Status == OK || rep.Status == Changed):
			res.Status, res.Message = Failed, fmt.Sprintf("it exited %d after it reported %q", code, rep.Status)
		default:
			res.Status, res.Message, res.Fix, res.Details = rep.Status, rep.Message, rep.Fix, rep.Details
			res.FixFromHook = rep.Fix != ""
		}
	} else {
		switch code {
		case exit.OK:
			res.Status = OK
		case exit.NeedsPerson:
			res.Status, res.Message = NeedsPerson, "a person is needed"
		case exit.NeedsRestart:
			res.Status, res.Message = NeedsRestart, "a restart is needed"
		default:
			res.Status, res.Message = Failed, fmt.Sprintf("exited %d", code)
		}
	}
	if res.Status == Failed && res.Fix == "" {
		res.Fix = rerun
	}
	// A report is text that a hook wrote, and a hook of an overlay is not code
	// of rigz. Each text is one row, for a person and in the JSON alike.
	res.Message, res.Fix = termtext.Line(res.Message), termtext.Line(res.Fix)
	plain := func(command string) string { return command }
	res.Fix = RunMarks(res.Fix, plain)
	res.Marked.Message = res.Message
	res.Message = RunMarks(res.Message, plain)
	for i, d := range res.Details {
		d = termtext.Line(d)
		res.Marked.Details = append(res.Marked.Details, d)
		res.Details[i] = RunMarks(d, plain)
	}
}

// FixIsCommand reports whether the fix of a result is a command line that a
// person can copy and run. A fix is one by the contract of a hook; a text
// with a comma and a space outside quotes is a sentence, such as "do this,
// then: that", and is shown as advice.
func FixIsCommand(fix string) bool {
	var quote rune
	last := rune(0)
	for _, c := range fix {
		switch {
		case quote != 0:
			if c == quote {
				quote = 0
			}
		case c == '\'' || c == '"':
			quote = c
		case c == ' ' && last == ',':
			return false
		}
		last = c
	}
	return strings.TrimSpace(fix) != ""
}

// env is the environment of a hook: that of rigz, with the variables of the contract.
func (r *Runner) env(m module.Module, hook, stateDir, result string) []string {
	out := ScriptEnv(r.Environ, r.Root, r.Self, m, stateDir, r.Enabled)
	out = append(out, "RIGZ_HOOK="+hook, "RIGZ_RESULT="+result)
	if r.DryRun {
		out = append(out, "RIGZ_DRY_RUN=1")
	}
	out = append(out, r.Extra...)
	if r.ModuleEnv != nil {
		out = append(out, r.ModuleEnv(m)...)
	}
	return out
}

// owned are the variables that rigz sets for a script. A value of the same
// name from the caller is dropped, so that a script never reads a stale one.
var owned = []string{
	"RIGZ_ROOT", "RIGZ_LIB", "RIGZ_BIN", "RIGZ_MODULES", "RIGZ_MODULE_ID", "RIGZ_MODULE_DIR",
	"RIGZ_DATA_DIR", "RIGZ_STATE_DIR", "RIGZ_HOOK", "RIGZ_RESULT", "RIGZ_DRY_RUN",
	"RIGZ_MODULE_SOURCE", "RIGZ_MODULE_PATHS", "RIGZ_EXTENSIONS", "RIGZ_LISTS", "RIGZ_LISTS_LEFT",
}

// ModuleVars are the variables that tell a script where the other modules
// are: RIGZ_MODULE_PATHS has one line "<id><tab><folder>" for every enabled
// module, and RIGZ_EXTENSIONS one line "<point><tab><file>" for every file of
// an enabled module on an extension point. A script reads them through
// module_dir and extension_files (lib/engine.sh).
func ModuleVars(modules []module.Module) []string {
	var dirs, ext []string
	for _, m := range modules {
		if !m.Enabled {
			continue
		}
		dirs = append(dirs, m.ID+"\t"+m.Dir)
		for _, point := range m.Extends {
			ext = append(ext, point+"\t"+m.ExtPath(point))
		}
	}
	return []string{"RIGZ_MODULE_PATHS=" + strings.Join(dirs, "\n"), "RIGZ_EXTENSIONS=" + strings.Join(ext, "\n")}
}

// ScriptEnv is the environment of an entry script or a hook of the module:
// the paths through which a script finds every other file, the binary to call
// rigz with, and the ids of the enabled modules.
func ScriptEnv(environ []string, root, self string, m module.Module, stateDir string, enabled []string) []string {
	out := make([]string, 0, len(environ)+len(owned))
	for _, kv := range environ {
		name, _, _ := strings.Cut(kv, "=")
		if !contains(owned, name) {
			out = append(out, kv)
		}
	}
	// A setting under its old name reaches the script under the new one.
	add, _ := OldEnv(out)
	out = append(out, add...)
	return append(out,
		"RIGZ_ROOT="+root,
		"RIGZ_LIB="+filepath.Join(root, "lib"),
		"RIGZ_BIN="+self,
		"RIGZ_MODULES="+strings.Join(enabled, " "),
		"RIGZ_MODULE_ID="+m.ID,
		"RIGZ_MODULE_SOURCE="+m.Source,
		"RIGZ_MODULE_DIR="+m.Dir,
		"RIGZ_DATA_DIR="+filepath.Join(m.Dir, "data"),
		"RIGZ_STATE_DIR="+stateDir,
	)
}

// Exit is the exit code of a run: 1 when a hook failed, else 3 when a step
// waits for a person, else 5 when a restart is needed, else 0.
func Exit(results []Result) int {
	code := exit.OK
	for _, r := range results {
		switch r.Status {
		case Failed:
			return exit.Failed
		case NeedsPerson:
			code = exit.NeedsPerson
		case NeedsRestart:
			if code == exit.OK {
				code = exit.NeedsRestart
			}
		}
	}
	return code
}

func contains(list []string, s string) bool {
	for _, v := range list {
		if v == s {
			return true
		}
	}
	return false
}
