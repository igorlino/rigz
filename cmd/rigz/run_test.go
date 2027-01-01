package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/platform"
	"github.com/igorlino/rigz/internal/registry"
)

// hookRoot builds a root whose modules have real hooks, and returns the
// variables of a run on it. base is required by mid, and mid by top.
func hookRoot(t *testing.T, files map[string]string) (string, map[string]string) {
	t.Helper()
	bash, err := exec.LookPath("bash")
	if err != nil {
		t.Skip("no bash on this machine")
	}
	bashPath = bash
	t.Cleanup(func() { bashPath = "/fake/bash" })
	dir := t.TempDir()
	all := map[string]string{
		"modules/core/module.json": `{"id": "core", "groups": {
			"core": {"title": "Core", "commands": {
				"doctor": {"desc": "check", "builtin": true},
				"setup": {"desc": "set up", "builtin": true},
				"update": {"desc": "update", "builtin": true}}},
			"tool": {"title": "Tools"}}}`,
		"modules/base/module.json": `{"id": "base", "groups": {"tool": {"commands": {"base": {"desc": "b", "tags": ["needs-sudo"]}}}}}`,
		"modules/base/base.sh":     "",
		"modules/mid/module.json":  `{"id": "mid", "requires": ["base"], "dryRun": ["update"]}`,
		"modules/top/module.json":  `{"id": "top", "requires": ["mid"]}`,
		"modules/wsl/module.json":  `{"id": "wsl", "os": ["linux"]}`,
	}
	for name, content := range files {
		all[name] = content
	}
	for name, content := range all {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if strings.Contains(name, "/hooks/") {
			content = "#!/usr/bin/env bash\n" + content + "\n"
		}
		if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	home := t.TempDir()
	return dir, map[string]string{"RIGZ_ROOT": dir, "RIGZ_PLATFORM_OS": "macos", "HOME": home, "TRACE": filepath.Join(home, "trace")}
}

// tracing is a hook that writes its module and its name to the file TRACE.
// The fake environment of a test does not reach a hook, so the path is in the text.
func tracing(vars map[string]string, more string) string {
	return `echo "$RIGZ_MODULE_ID:$RIGZ_HOOK" >>'` + vars["TRACE"] + "'\n" + more
}

func trace(t *testing.T, vars map[string]string) string {
	t.Helper()
	data, _ := os.ReadFile(vars["TRACE"])
	return strings.Join(strings.Fields(string(data)), " ")
}

// put writes one more file of the root.
func put(t *testing.T, dir, name, content string) {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("#!/usr/bin/env bash\n"+content+"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
}

// setup runs install, then configure, of each module in the order of requires.
// A failed hook skips the rest of its module and the modules that require it.
func TestSetupOrderAndFailure(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	for _, id := range []string{"base", "mid", "top", "core"} {
		put(t, dir, "modules/"+id+"/hooks/install.sh", tracing(vars, ""))
		put(t, dir, "modules/"+id+"/hooks/configure.sh", tracing(vars, ""))
	}
	got := invoke(vars, nil, "setup")
	want := "core:install core:configure base:install base:configure mid:install mid:configure top:install top:configure"
	if got.code != exit.OK || trace(t, vars) != want {
		t.Fatalf("code %d, ran %q, want %q\n%s%s", got.code, trace(t, vars), want, got.stdout, got.stderr)
	}
	if !strings.Contains(got.stdout, "==> mid (install)") || !strings.Contains(got.stdout, "Setup: 8 ok.") {
		t.Errorf("stdout:\n%s", got.stdout)
	}

	os.Remove(vars["TRACE"])
	put(t, dir, "modules/mid/hooks/install.sh", tracing(vars, "echo no network; exit 1"))
	got = invoke(vars, nil, "setup")
	want = "core:install core:configure base:install base:configure mid:install"
	if got.code != exit.Failed || trace(t, vars) != want {
		t.Fatalf("code %d, ran %q, want %q", got.code, trace(t, vars), want)
	}
	for _, text := range []string{"no network", "mid (install)", "failed: exited 1", "        run:\n          rigz setup mid\n", "top (install)", "mid failed, and this module requires it", "1 skipped, 1 failed"} {
		if !strings.Contains(got.stdout, text) {
			t.Errorf("stdout lacks %q:\n%s", text, got.stdout)
		}
	}

	// A word limits the run to one module, or to the modules of a group.
	os.Remove(vars["TRACE"])
	got = invoke(vars, nil, "setup", "top")
	if got.code != exit.OK || trace(t, vars) != "top:install top:configure" {
		t.Errorf("one module: code %d, ran %q", got.code, trace(t, vars))
	}
	os.Remove(vars["TRACE"])
	got = invoke(vars, nil, "setup", "tool")
	if got.code != exit.OK || trace(t, vars) != "base:install base:configure" {
		t.Errorf("one group: code %d, ran %q", got.code, trace(t, vars))
	}
	got = invoke(vars, nil, "setup", "nothing")
	if got.code != exit.Usage || !strings.Contains(got.stderr, "not a module and not a group") {
		t.Errorf("an unknown word: code %d stderr %q", got.code, got.stderr)
	}
	got = invoke(vars, nil, "setup", "wsl")
	if got.code != exit.Usage || !strings.Contains(got.stderr, "runs on linux only") {
		t.Errorf("a module of the other system: code %d stderr %q", got.code, got.stderr)
	}
	got = invoke(vars, nil, "setup", "--fix")
	if got.code != exit.Usage || !strings.Contains(got.stderr, "no flag --fix") {
		t.Errorf("a flag of another command: code %d stderr %q", got.code, got.stderr)
	}
}

// setup --uninstall runs the uninstall hooks in the reverse order.
func TestSetupUninstall(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	for _, id := range []string{"base", "mid", "top"} {
		put(t, dir, "modules/"+id+"/hooks/uninstall.sh", tracing(vars, ""))
	}
	got := invoke(vars, nil, "setup", "--uninstall")
	if got.code != exit.OK || trace(t, vars) != "top:uninstall mid:uninstall base:uninstall" {
		t.Errorf("code %d, ran %q\n%s", got.code, trace(t, vars), got.stdout)
	}
}

// update runs the update hooks; under --dry-run only the ones that have a dry run.
func TestUpdateAndDryRun(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	put(t, dir, "modules/base/hooks/update.sh", tracing(vars, ""))
	put(t, dir, "modules/mid/hooks/update.sh", tracing(vars, `echo "dry=${RIGZ_DRY_RUN-no}"`))
	got := invoke(vars, nil, "update")
	if got.code != exit.OK || trace(t, vars) != "base:update mid:update" || !strings.Contains(got.stdout, "dry=no") {
		t.Fatalf("code %d, ran %q\n%s", got.code, trace(t, vars), got.stdout)
	}
	os.Remove(vars["TRACE"])
	got = invoke(vars, nil, "update", "-n")
	if got.code != exit.OK || trace(t, vars) != "mid:update" {
		t.Fatalf("dry run: code %d, ran %q", got.code, trace(t, vars))
	}
	for _, text := range []string{"dry=1", "base (update)", "would run, no dry run"} {
		if !strings.Contains(got.stdout, text) {
			t.Errorf("dry run: stdout lacks %q:\n%s", text, got.stdout)
		}
	}
}

// doctor keeps the output of a check and shows it for a failure. For a step
// that waits for a person or a restart it names the command that shows it.
// The exit code follows the worst result.
func TestDoctor(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	put(t, dir, "modules/base/hooks/check.sh", "echo base-log")
	put(t, dir, "modules/mid/hooks/check.sh", "echo mid-log; exit 5")
	got := invoke(vars, nil, "doctor")
	if got.code != exit.NeedsRestart {
		t.Fatalf("code %d\n%s%s", got.code, got.stdout, got.stderr)
	}
	for _, text := range []string{"✅  base", "mid", "needs-restart", "        details: rigz doctor -v mid\n", "2 modules checked: 1 needs-restart, 1 ok."} {
		if !strings.Contains(got.stdout, text) {
			t.Errorf("stdout lacks %q:\n%s", text, got.stdout)
		}
	}
	if strings.Contains(got.stdout, "base-log") || strings.Contains(got.stdout, "mid-log") || strings.Contains(got.stdout, "wsl") {
		t.Errorf("stdout shows the log of a check that did not fail, or a module of the other system:\n%s", got.stdout)
	}
	if got = invoke(vars, nil, "doctor", "-v", "mid"); !strings.Contains(got.stdout, "      mid-log\n") || strings.Contains(got.stdout, "details:") {
		t.Errorf("-v mid:\n%s", got.stdout)
	}
	if got = invoke(vars, nil, "doctor", "-v", "base"); !strings.Contains(got.stdout, "base-log") || strings.Contains(got.stdout, "mid") {
		t.Errorf("-v base:\n%s", got.stdout)
	}
	if got = invoke(vars, nil, "doctor", "-q"); strings.Contains(got.stdout, "base") || !strings.Contains(got.stdout, "mid") {
		t.Errorf("-q:\n%s", got.stdout)
	}

	// A check that failed runs again after the fix.
	state := filepath.Join(vars["HOME"], "fixed")
	put(t, dir, "modules/mid/hooks/check.sh", "[[ -f '"+state+"' ]] || { echo not-set-up; exit 1; }")
	put(t, dir, "modules/mid/hooks/configure.sh", tracing(vars, "touch '"+state+"'"))
	put(t, dir, "modules/base/hooks/configure.sh", tracing(vars, ""))
	got = invoke(vars, nil, "doctor")
	if got.code != exit.Failed || !strings.Contains(got.stdout, "        run:\n          rigz doctor --fix mid\n      not-set-up\n") || !strings.Contains(got.stdout, "rigz doctor --fix\n") {
		t.Errorf("a failed check: code %d\n%s", got.code, got.stdout)
	}
	got = invoke(vars, nil, "doctor", "--fix")
	if got.code != exit.OK || trace(t, vars) != "mid:configure" {
		t.Errorf("--fix: code %d, ran %q\n%s", got.code, trace(t, vars), got.stdout)
	}
}

// With --json the results are one document on stdout, and the text is on stderr.
func TestDoctorJSON(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	put(t, dir, "modules/base/hooks/check.sh", `printf '{"schema":1,"status":"failed","message":"no <brew>","fix":"brew install x"}' >"$RIGZ_RESULT"; exit 1`)
	if err := os.MkdirAll(filepath.Join(vars["HOME"], ".config", "rigz"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(vars["HOME"], ".config", "rigz", "config.json"), []byte(`{"schema":1,"modules":{"disabled":["mid"]}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	got := invoke(vars, nil, "doctor", "-j")
	var doc document
	if err := json.Unmarshal([]byte(got.stdout), &doc); err != nil {
		t.Fatalf("stdout is not JSON: %v\n%s", err, got.stdout)
	}
	if got.code != exit.Failed || doc.Exit != exit.Failed || doc.Schema != 1 || doc.Command != "doctor" || len(doc.Results) != 1 {
		t.Fatalf("code %d, document %+v", got.code, doc)
	}
	if r := doc.Results[0]; r.Module != "base" || r.Hook != "check" || r.Status != "failed" || r.Message != "no <brew>" || r.Fix != "brew install x" {
		t.Errorf("result %+v", r)
	}
	if len(doc.Disabled) != 2 || doc.Disabled[0].ID != "mid" || doc.Disabled[1].ID != "top" {
		t.Errorf("disabled %+v", doc.Disabled)
	}
	if !strings.Contains(got.stdout, "no <brew>") {
		t.Errorf("the JSON escapes HTML:\n%s", got.stdout)
	}
}

// rigz module lists, disables, enables and removes.
func TestModuleCommands(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	put(t, dir, "modules/top/hooks/uninstall.sh", tracing(vars, ""))
	put(t, dir, "modules/mid/hooks/uninstall.sh", tracing(vars, "exit 1"))

	got := invoke(vars, nil, "module", "list")
	if got.code != exit.OK || !strings.Contains(got.stdout, "top") || !strings.Contains(got.stdout, "disabled: runs on linux only") {
		t.Fatalf("list: code %d\n%s", got.code, got.stdout)
	}
	got = invoke(vars, nil, "module", "list", "-j")
	var doc struct {
		Modules []struct {
			ID      string
			Enabled bool
			Hooks   []string
		}
	}
	if err := json.Unmarshal([]byte(got.stdout), &doc); err != nil || len(doc.Modules) != 5 || doc.Modules[0].ID != "core" {
		t.Fatalf("list -j: %v\n%s", err, got.stdout)
	}

	// A module that an enabled module requires is not removed.
	got = invoke(vars, nil, "module", "remove", "base", "-y")
	if got.code != exit.Refused || !strings.Contains(got.stderr, "mid, top") {
		t.Errorf("remove base: code %d stderr %q", got.code, got.stderr)
	}
	// Without a terminal a removal needs --yes.
	got = invoke(vars, nil, "module", "remove", "top")
	if got.code != exit.NeedsPerson || trace(t, vars) != "" {
		t.Errorf("remove without --yes: code %d, ran %q", got.code, trace(t, vars))
	}
	got = invoke(vars, nil, "module", "remove", "top", "--yes")
	if got.code != exit.OK || trace(t, vars) != "top:uninstall" {
		t.Fatalf("remove top: code %d, ran %q\n%s%s", got.code, trace(t, vars), got.stdout, got.stderr)
	}
	got = invoke(vars, nil, "module", "list")
	if !strings.Contains(got.stdout, "disabled in the local file (enable it: rigz module enable top)") {
		t.Errorf("list after the removal:\n%s", got.stdout)
	}
	// A module whose uninstall hook failed stays enabled.
	got = invoke(vars, nil, "module", "remove", "mid", "-y")
	if got.code != exit.Failed {
		t.Errorf("remove mid: code %d", got.code)
	}
	if got = invoke(vars, nil, "setup", "mid"); got.code != exit.OK {
		t.Errorf("mid is not enabled after its failed removal: code %d stderr %q", got.code, got.stderr)
	}

	// Disabling a module that others require asks first, because they stop loading too.
	got = invoke(vars, nil, "module", "disable", "base")
	if got.code != exit.NeedsPerson || !strings.Contains(got.stderr, "mid") {
		t.Errorf("disable base: code %d stderr %q", got.code, got.stderr)
	}
	terminal, answers = true, "y\n"
	got = invoke(vars, nil, "module", "disable", "base")
	terminal, answers = false, ""
	if got.code != exit.OK {
		t.Fatalf("disable base in a terminal: code %d stderr %q", got.code, got.stderr)
	}
	// A command of a disabled module exits 2 and says why.
	got = invoke(vars, nil, "tool", "base")
	if got.code != exit.Usage || got.argv != nil || !strings.Contains(got.stderr, "module base, which is disabled") {
		t.Errorf("a command of a disabled module: code %d argv %v stderr %q", got.code, got.argv, got.stderr)
	}
	if got = invoke(vars, nil, "module", "enable", "base"); got.code != exit.OK {
		t.Errorf("enable: code %d", got.code)
	}
	if got = invoke(vars, nil, "tool", "base"); got.argv == nil {
		t.Errorf("the command does not run after enable: %q", got.stderr)
	}
	env := strings.Join(got.environ, "\n")
	for _, want := range []string{"RIGZ_MODULE_ID=base", "RIGZ_MODULE_DIR=" + filepath.Join(dir, "modules/base"), "RIGZ_BIN=/fake/rigz", "RIGZ_MODULES=core base mid", "RIGZ_STATE_DIR=" + filepath.Join(vars["HOME"], ".local/state/rigz/modules/base")} {
		if !strings.Contains(env, want) {
			t.Errorf("the environment of a command lacks %q:\n%s", want, env)
		}
	}
	for _, args := range [][]string{{"module", "disable", "core"}, {"module", "remove", "core", "-y"}} {
		if got = invoke(vars, nil, args...); got.code != exit.Refused {
			t.Errorf("%v: code %d", args, got.code)
		}
	}
	for _, args := range [][]string{{"module", "nothing"}, {"module", "enable"}, {"module", "enable", "nothing"}, {"module", "list", "-x"}} {
		if got = invoke(vars, nil, args...); got.code != exit.Usage {
			t.Errorf("%v: code %d", args, got.code)
		}
	}
}

// rigz step runs one command as root, for a module that declares needs-sudo.
func TestStep(t *testing.T) {
	_, vars := hookRoot(t, nil)
	sudoOK := func(ok bool) {
		zshAnswer = func([]string) error {
			if ok {
				return nil
			}
			return os.ErrPermission
		}
	}
	defer func() { zshAnswer, attached, attachedCode, terminal, answers = nil, nil, 0, false, "" }()
	with := func(more map[string]string) map[string]string {
		out := map[string]string{}
		for k, v := range vars {
			out[k] = v
		}
		for k, v := range more {
			out[k] = v
		}
		return out
	}
	run := func(v map[string]string) call {
		attached = nil
		return invoke(v, nil, "step", "--elevated", "--", "apt-get", "install", "-y", "a b")
	}
	approved := map[string]string{"RIGZ_MODULE_ID": "base", approvedVar: "1"}

	// With a sudo ticket, the command runs with its arguments as a list.
	sudoOK(true)
	attachedCode = 7
	got := run(with(approved))
	if got.code != 7 || len(attached) != 1 || strings.Join(attached[0], "|") != "sudo|-n|--|apt-get|install|-y|a b" {
		t.Errorf("with a ticket: code %d, ran %v, stderr %q", got.code, attached, got.stderr)
	}
	attachedCode = 0
	// Without a ticket and without a terminal, nobody can type the password.
	sudoOK(false)
	if got = run(with(approved)); got.code != exit.NeedsPerson || attached != nil {
		t.Errorf("no ticket, no terminal: code %d, ran %v", got.code, attached)
	}
	terminal = true
	if got = run(with(approved)); got.code != exit.OK || strings.Join(attached[0], "|") != "sudo|--|apt-get|install|-y|a b" || !strings.Contains(got.stderr, "base runs as root: apt-get install -y 'a b'") {
		t.Errorf("no ticket, a terminal: code %d, ran %v, stderr %q", got.code, attached, got.stderr)
	}
	// The modules of a checkout need a yes before they run as root.
	sudoOK(true)
	answers = "n\n"
	if got = run(with(map[string]string{"RIGZ_MODULE_ID": "base"})); got.code != exit.Refused || attached != nil {
		t.Errorf("checkout, answer no: code %d, ran %v", got.code, attached)
	}
	answers = "y\n"
	if got = run(with(map[string]string{"RIGZ_MODULE_ID": "base"})); got.code != exit.OK || len(attached) != 1 {
		t.Errorf("checkout, answer yes: code %d, ran %v", got.code, attached)
	}
	terminal = false
	if got = run(with(map[string]string{"RIGZ_MODULE_ID": "base"})); got.code != exit.NeedsPerson || attached != nil {
		t.Errorf("checkout, no terminal: code %d, ran %v", got.code, attached)
	}
	// A script can ask whether root is ready, without a prompt.
	sudoOK(true)
	if got = invoke(vars, nil, "step", "--ready"); got.code != exit.OK {
		t.Errorf("--ready with a ticket: code %d", got.code)
	}
	sudoOK(false)
	if got = invoke(vars, nil, "step", "--ready"); got.code != exit.NeedsPerson {
		t.Errorf("--ready without a ticket: code %d", got.code)
	}
	sudoOK(true)
	// Under a dry run nothing is elevated.
	if got = run(with(map[string]string{"RIGZ_MODULE_ID": "base", "RIGZ_DRY_RUN": "1"})); got.code != exit.OK || attached != nil || !strings.Contains(got.stdout, "would run as root: apt-get") {
		t.Errorf("dry run: code %d, ran %v, stdout %q", got.code, attached, got.stdout)
	}
	// A module without the tag, a disabled module and no module at all run nothing.
	for _, id := range []string{"mid", "wsl", "nothing", ""} {
		if got = run(with(map[string]string{"RIGZ_MODULE_ID": id, approvedVar: "1"})); got.code != exit.Refused || attached != nil {
			t.Errorf("module %q: code %d, ran %v", id, got.code, attached)
		}
	}
	for _, args := range [][]string{{"step"}, {"step", "--elevated"}, {"step", "--elevated", "--"}, {"step", "ls"}, {"step", "--elevated", "ls", "-l"}} {
		if got = invoke(with(approved), nil, args...); got.code != exit.Usage {
			t.Errorf("%v: code %d", args, got.code)
		}
	}
}

// rigz does not run as root: it asks for sudo itself.
func TestRefusesRoot(t *testing.T) {
	dir := fakeRoot(t)
	euid = 0
	defer func() { euid = 501 }()
	got := invoke(map[string]string{"RIGZ_ROOT": dir}, nil, "tool", "git")
	if got.code != exit.Refused || got.argv != nil || !strings.Contains(got.stderr, "do not run rigz as root") {
		t.Errorf("code %d argv %v stderr %q", got.code, got.argv, got.stderr)
	}
	if got = invoke(nil, nil, "--version"); got.code != exit.OK {
		t.Errorf("--version as root: code %d", got.code)
	}
}

// A core command without the mark "builtin" still runs its entry script.
func TestBuiltinNeedsTheMark(t *testing.T) {
	dir := fakeRoot(t)
	got := invoke(map[string]string{"RIGZ_ROOT": dir}, nil, "doctor", "-s")
	if len(got.argv) != 3 || got.argv[1] != filepath.Join(dir, "modules/core/doctor.sh") {
		t.Errorf("ran %v", got.argv)
	}
}

// A run asks for sudo once, before the first hook, when a module of the run can ask for root.
func TestSudoUpFront(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	put(t, dir, "modules/base/hooks/update.sh", `echo "approved=${RIGZ_ELEVATION_APPROVED-no}"`)
	defer func() { zshAnswer, attached, terminal, answers = nil, nil, false, "" }()
	zshAnswer = func([]string) error { return os.ErrPermission }

	// Without a terminal nobody is asked, and the hooks still run.
	got := invoke(vars, nil, "update")
	if got.code != exit.OK || attached != nil || !strings.Contains(got.stdout, "approved=no") {
		t.Errorf("no terminal: code %d, ran %v\n%s", got.code, attached, got.stdout)
	}
	// In a terminal the checkout is confirmed first, then sudo asks for the password.
	terminal, answers = true, "y\n"
	got = invoke(vars, nil, "update")
	if got.code != exit.OK || len(attached) != 1 || strings.Join(attached[0], " ") != "sudo -v" || !strings.Contains(got.stdout, "approved=1") {
		t.Errorf("terminal: code %d, ran %v\n%s", got.code, attached, got.stdout)
	}
	if !strings.Contains(got.stderr, "these can run commands as root: base") {
		t.Errorf("stderr %q", got.stderr)
	}
	attached, answers = nil, "n\n"
	got = invoke(vars, nil, "update")
	if got.code != exit.Refused || attached != nil || strings.Contains(got.stdout, "approved") {
		t.Errorf("answer no: code %d, ran %v\n%s", got.code, attached, got.stdout)
	}
	// The manifest can say which hooks need root: the others ask for nothing.
	base := func(hooks string) {
		t.Helper()
		body := `{"id": "base", "sudoHooks": ` + hooks + `, "groups": {"tool": {"commands": {"base": {"desc": "b", "tags": ["needs-sudo"]}}}}}`
		if err := os.WriteFile(filepath.Join(dir, "modules/base/module.json"), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for hooks, asks := range map[string]bool{`[]`: false, `["configure"]`: false, `["update"]`: true} {
		base(hooks)
		attached, answers = nil, "y\n"
		got = invoke(vars, nil, "update")
		if got.code != exit.OK || (len(attached) == 1) != asks || strings.Contains(got.stderr, "as root") != asks {
			t.Errorf("sudoHooks %s: code %d, ran %v\n%s", hooks, got.code, attached, got.stderr)
		}
	}
	// A run without such a module, and a dry run, ask for nothing.
	attached, answers = nil, ""
	if got = invoke(vars, nil, "update", "mid"); got.code != exit.OK || attached != nil {
		t.Errorf("no sudo module: code %d, ran %v", got.code, attached)
	}
}

// The modules of this repository load on both systems, the binary knows every
// command that a manifest marks as builtin, and every file in a hooks folder
// has the name of a hook.
func TestRepositoryModules(t *testing.T) {
	root := filepath.Join("..", "..")
	reg, err := registry.Load(root)
	if err != nil {
		t.Fatal(err)
	}
	for name, cmd := range reg.Groups[registry.CoreGroup].Commands {
		if _, ok := builtins[name]; cmd.Builtin && !ok {
			t.Errorf("the manifest marks %s as builtin, and the binary does not run it", name)
		}
	}
	for _, system := range []string{platform.MacOS, platform.Linux} {
		modules, err := module.Load([]registry.Root{registry.CoreRoot(root)}, system, nil, nil)
		if err != nil {
			t.Fatalf("%s: %v", system, err)
		}
		for _, m := range modules {
			if !m.Enabled && !m.OtherSystem {
				t.Errorf("%s: %s is disabled: %s", system, m.ID, m.Reason)
			}
		}
	}
	files, _ := filepath.Glob(filepath.Join(root, "modules", "*", module.HooksDir, "*"))
	if len(files) == 0 {
		t.Fatal("no hook in the repository")
	}
	for _, file := range files {
		name := strings.TrimSuffix(filepath.Base(file), ".sh")
		if !slices.Contains(module.Hooks, name) || !strings.HasSuffix(file, ".sh") {
			t.Errorf("%s does not have the name of a hook", file)
		}
	}
}

// What a hook reports is cleaned before it is printed and before it goes into
// the JSON, and a fix that is a sentence is shown as advice, not as a command.
func TestReportOfAHookIsCleaned(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	report := `{"schema":1,"status":"needs-person","message":"sign\u001b[2J in\nnow","fix":"move the file, then: rigz setup mid","details":["one\u009btwo"]}`
	put(t, dir, "modules/mid/hooks/check.sh", "printf '%s' '"+report+"' > \"$RIGZ_RESULT\"; printf 'log\\033[2Jline\\033[32mgreen\\n'; exit 3")
	got := invoke(vars, nil, "doctor", "-v", "mid")
	for _, text := range []string{"needs-person: sign�[2J in now\n", "        - one�two\n", "        do: move the file, then: rigz setup mid\n", "      logline\x1b[32mgreen\x1b[0m\n"} {
		if !strings.Contains(got.stdout, text) {
			t.Errorf("stdout lacks %q:\n%q", text, got.stdout)
		}
	}
	if strings.Contains(got.stdout, "\x1b[2J") || strings.Contains(got.stdout, "run:") {
		t.Errorf("an escape sequence of the hook, or a sentence as a command:\n%q", got.stdout)
	}
	got = invoke(vars, nil, "doctor", "-j", "mid")
	if !strings.Contains(got.stdout, `"message": "sign�[2J in now"`) || !strings.Contains(got.stdout, `"one�two"`) {
		t.Errorf("the JSON is not cleaned:\n%s", got.stdout)
	}
}

func TestResultPrinter(t *testing.T) {
	person := engine.Result{Module: "mid", Hook: "check", Status: engine.NeedsPerson, Message: "no key", Fix: "rigz tool git -k <name>", FixFromHook: true}
	var b strings.Builder
	resultPrinter{w: &b, style: rigzStyle(true)}.result(person, false, "rigz doctor -v mid")
	want := "  ⚠️   mid              needs-person: no key\n" +
		"        \x1b[1mrun:\x1b[22m\n          \x1b[32mrigz tool git\x1b[39m \x1b[36m-k\x1b[39m \x1b[4;33m<name>\x1b[24;39m\n" +
		"        \x1b[2mdetails:\x1b[22m \x1b[32mrigz doctor\x1b[39m \x1b[36m-v\x1b[39m \x1b[32mmid\x1b[39m\n"
	if b.String() != want {
		t.Errorf("with color:\n got %q\nwant %q", b.String(), want)
	}

	// The fix of a hook of an overlay names the overlay and has no color; the
	// fix that rigz wrote for that module is a command of rigz.
	p := resultPrinter{style: rigzStyle(true), overlay: map[string]string{"mid": "acme"}}
	b.Reset()
	p.w = &b
	p.result(person, false, "")
	if got := b.String(); !strings.Contains(got, "        run (from the overlay acme):\n          rigz tool git -k <name>\n") {
		t.Errorf("a fix of an overlay:\n%q", got)
	}
	b.Reset()
	person.FixFromHook = false
	p.result(person, false, "")
	if got := b.String(); !strings.Contains(got, "\x1b[1mrun:\x1b[22m\n") {
		t.Errorf("a fix of rigz for a module of an overlay:\n%q", got)
	}
	b.Reset()
	person.Status = engine.OK
	p.result(person, false, "")
	if got := b.String(); strings.Contains(got, "run") {
		t.Errorf("a good result shows a fix:\n%q", got)
	}
}

// Two commands on one row are two, and a setting before a command is not its name.
func TestRigzStyle(t *testing.T) {
	for in, want := range map[string]string{
		"brew update && brew upgrade x": "\x1b[32mbrew update\x1b[39m && \x1b[32mbrew upgrade x\x1b[39m",
		"RIGZ_A=1 rigz update apps":     "\x1b[35mRIGZ_A=1\x1b[39m \x1b[32mrigz update apps\x1b[39m",
	} {
		if got := rigzStyle(true).Command(in); got != want {
			t.Errorf("%s:\n got %q\nwant %q", in, got, want)
		}
	}
}

// A command that a hook marks has the colors of a command, and nothing else
// has: no guess from the words. The text of an overlay stays plain, and no
// output shows the mark.
func TestMarkedCommands(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	put(t, dir, "modules/base/hooks/update.sh", `printf '%s' '{"schema":1,"status":"ok","message":"off (install it: {{run: op signin}})","details":["review: x (bump: {{run: rigz sbx build -u}}; or: {{run: rigz x}})","skipped: apt: sudo needs a password, run: rigz y"]}' >"$RIGZ_RESULT"`)
	plain := "off (install it: op signin)\n        - review: x (bump: rigz sbx build -u; or: rigz x)\n        - skipped: apt: sudo needs a password, run: rigz y\n"
	if got := invoke(vars, nil, "update"); !strings.Contains(got.stdout, plain) {
		t.Errorf("without color:\n%s", got.stdout)
	}
	if got := invoke(vars, nil, "update", "-j"); strings.Contains(got.stdout, "{{") || !strings.Contains(got.stdout, `"review: x (bump: rigz sbx build -u; or: rigz x)"`) {
		t.Errorf("JSON:\n%s", got.stdout)
	}

	put(t, dir, "modules/base/hooks/update.sh", `printf '%s' '{"schema":1,"status":"failed","message":"m {{run: echo ${X}}}","fix":"{{run: rigz x}}"}' >"$RIGZ_RESULT"`)
	if got := invoke(vars, nil, "update"); strings.Contains(got.stdout, "{{") || !strings.Contains(got.stdout, "m echo ${X}\n        run:\n          rigz x\n") {
		t.Errorf("a mark in the fix, and a brace at the end:\n%s", got.stdout)
	}

	res := engine.Result{
		Module: "base", Status: engine.Failed, Message: "off: op signin", Details: []string{"a rigz x -u", "b"},
		Marked: engine.Marked{Message: "off: {{run: op signin}}", Details: []string{"a {{run: rigz x -u}}", "b"}},
	}
	for overlay, want := range map[string]string{
		"":     "failed: off: \x1b[32mop signin\x1b[39m\n        - a \x1b[32mrigz x\x1b[39m \x1b[36m-u\x1b[39m\n        - b\n",
		"acme": "failed: off: op signin\n        - a rigz x -u\n        - b\n",
	} {
		var b strings.Builder
		p := resultPrinter{w: &b, style: rigzStyle(true), overlay: map[string]string{}}
		if overlay != "" {
			p.overlay["base"] = overlay
		}
		p.result(res, false, "")
		if !strings.Contains(b.String(), want) {
			t.Errorf("overlay %q:\n got %q\nwant %q", overlay, b.String(), want)
		}
	}
}

func TestShownCommand(t *testing.T) {
	got := shownCommand([]string{"tee", "/etc/a file", "it's", "a\nb\x1b[2J", "--x=~"})
	if want := `tee '/etc/a file' 'it'\''s' "a\nb\x1b[2J" '--x=~'`; got != want {
		t.Errorf("got %s\nwant %s", got, want)
	}
}

func TestCompletionLine(t *testing.T) {
	for in, want := range map[string]string{
		"build\tthe build\n":           "build\tthe build\n",
		"build\tthe\x1b[2J build\tx\n": "build\tthe\ufffd[2J build x\n",
		"word\n":                       "word\n",
		"last\tno line end":            "last\tno line end",
		"":                             "",
		"\n":                           "\n",
	} {
		if got := completionLine(in); got != want {
			t.Errorf("completionLine(%q) = %q, want %q", in, got, want)
		}
	}
}
