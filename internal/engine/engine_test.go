package engine

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/registry"
)

// hook writes one hook of the module "m" and returns the runner and the module.
func hook(t *testing.T, name, body string, manifest string) (*Runner, module.Module) {
	t.Helper()
	bash, err := exec.LookPath("bash")
	if err != nil {
		t.Skip("no bash on this machine")
	}
	root := t.TempDir()
	dir := filepath.Join(root, "modules", "m")
	if err := os.MkdirAll(filepath.Join(dir, "hooks"), 0o755); err != nil {
		t.Fatal(err)
	}
	if manifest == "" {
		manifest = `{"id": "m"}`
	}
	files := map[string]string{
		filepath.Join(dir, "module.json"):       manifest,
		filepath.Join(dir, "hooks", name+".sh"): "#!/usr/bin/env bash\n" + body + "\n",
	}
	for path, content := range files {
		if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	modules, err := module.Load([]registry.Root{registry.CoreRoot(root)}, "macos", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	r := &Runner{Root: root, StateDir: t.TempDir(), Bash: bash, Self: "/fake/rigz", Environ: append(os.Environ(), "RIGZ_HOOK=stale"), Enabled: []string{"m", "other"}}
	return r, modules[0]
}

// Without a report, the exit code decides the result.
func TestExitCodeDecides(t *testing.T) {
	cases := []struct {
		body   string
		status Status
		fix    string
	}{
		{"exit 0", OK, ""},
		{"exit 3", NeedsPerson, ""},
		{"exit 5", NeedsRestart, ""},
		{"exit 1", Failed, "rigz setup m"},
		{"exit 7", Failed, "rigz setup m"},
		{"echo ok; echo '{\"status\":\"failed\"}'", OK, ""},
	}
	for _, c := range cases {
		r, m := hook(t, "install", c.body, "")
		got := r.Run(m, "install", "rigz setup m")
		if got.Status != c.status || got.Fix != c.fix || got.Module != "m" || got.Hook != "install" {
			t.Errorf("%q: %+v, want status %q fix %q", c.body, got, c.status, c.fix)
		}
	}
}

// A hook reports through the file that RIGZ_RESULT names. What it prints is a log.
func TestReportDecides(t *testing.T) {
	write := func(doc string) string { return "printf '%s' '" + doc + "' >\"$RIGZ_RESULT\"" }
	cases := []struct {
		name, body string
		status     Status
		message    string
	}{
		{"changed", write(`{"schema":1,"status":"changed","message":"two shims","details":["s-a","s-b"]}`), Changed, "two shims"},
		{"needs a person, exit 0", write(`{"schema":1,"status":"needs-person","message":"sign in","fix":"op signin"}`), NeedsPerson, "sign in"},
		{"failed and exit 1", write(`{"schema":1,"status":"failed","message":"no brew"}`) + "; exit 1", Failed, "no brew"},
		{"ok, then a crash", write(`{"schema":1,"status":"ok","message":"fine"}`) + "; exit 9", Failed, `it exited 9 after it reported "ok"`},
		{"another schema", write(`{"schema":2,"status":"ok"}`), Failed, "schema 2"},
		{"an unknown result", write(`{"schema":1,"status":"great"}`), Failed, `unknown result "great"`},
		{"not JSON", write(`status: ok`), Failed, "not JSON"},
	}
	for _, c := range cases {
		r, m := hook(t, "install", c.body, "")
		got := r.Run(m, "install", "rerun")
		if got.Status != c.status || !strings.Contains(got.Message, c.message) {
			t.Errorf("%s: %+v", c.name, got)
		}
		if c.name == "changed" && strings.Join(got.Details, ",") != "s-a,s-b" {
			t.Errorf("details %v", got.Details)
		}
		if c.name == "needs a person, exit 0" && got.Fix != "op signin" {
			t.Errorf("fix %q", got.Fix)
		}
	}
}

// A hook gets the variables of the contract, and no stale value of the caller.
func TestEnvironment(t *testing.T) {
	r, m := hook(t, "configure", `printf '%s\n' "$RIGZ_MODULE_ID|$RIGZ_HOOK|$RIGZ_BIN|$RIGZ_MODULES|${RIGZ_DRY_RUN-unset}|$EXTRA"
[[ "$RIGZ_MODULE_DIR" == "$RIGZ_ROOT/modules/m" && "$RIGZ_DATA_DIR" == "$RIGZ_MODULE_DIR/data" && "$RIGZ_LIB" == "$RIGZ_ROOT/lib" ]] || exit 1
[[ -d "$RIGZ_STATE_DIR" && -f "$RIGZ_RESULT" ]] || exit 1`, "")
	r.Extra = []string{"EXTRA=x"}
	got := r.Run(m, "configure", "")
	if got.Status != OK || strings.TrimSpace(got.Log) != "m|configure|/fake/rigz|m other|unset|x" {
		t.Errorf("%+v", got)
	}
	if _, err := os.Stat(filepath.Join(r.StateDir, "modules", "m")); err != nil {
		t.Errorf("the state folder of the module is missing: %v", err)
	}
}

// A hook that passes its time limit is stopped, with what it started.
func TestTimeLimit(t *testing.T) {
	r, m := hook(t, "check", "sleep 30 & wait", `{"id": "m", "timeout": {"check": 1}}`)
	start := time.Now()
	got := r.Run(m, "check", "rigz doctor m")
	if got.Status != Failed || !strings.Contains(got.Message, "time limit of 1 seconds") || got.Fix != "rigz doctor m" {
		t.Errorf("%+v", got)
	}
	if took := time.Since(start); took > 10*time.Second {
		t.Errorf("the run took %s", took)
	}
}

// Under a dry run, only a hook that the manifest lists in dryRun runs.
func TestDryRun(t *testing.T) {
	r, m := hook(t, "update", `echo "dry=$RIGZ_DRY_RUN"`, `{"id": "m", "dryRun": ["update"]}`)
	r.DryRun = true
	if got := r.Run(m, "update", ""); got.Status != OK || strings.TrimSpace(got.Log) != "dry=1" {
		t.Errorf("a hook with a dry run: %+v", got)
	}
	if got := r.Run(m, "install", ""); got.Status != Skipped || got.Message != "would run, no dry run" {
		t.Errorf("a hook without a dry run: %+v", got)
	}
}

// The output of a hook goes to Log while the hook runs, when there is one.
func TestLiveLog(t *testing.T) {
	r, m := hook(t, "install", "echo to-out; echo to-err >&2", "")
	var log strings.Builder
	r.Log = &log
	got := r.Run(m, "install", "")
	if got.Log != "" || !strings.Contains(log.String(), "to-out") || !strings.Contains(log.String(), "to-err") {
		t.Errorf("log %q, kept %q", log.String(), got.Log)
	}
}

func TestExit(t *testing.T) {
	res := func(statuses ...Status) []Result {
		var out []Result
		for _, s := range statuses {
			out = append(out, Result{Status: s})
		}
		return out
	}
	cases := []struct {
		results []Result
		code    int
	}{
		{res(), exit.OK},
		{res(OK, Changed, Skipped), exit.OK},
		{res(OK, NeedsRestart), exit.NeedsRestart},
		{res(NeedsRestart, NeedsPerson), exit.NeedsPerson},
		{res(NeedsPerson, NeedsRestart), exit.NeedsPerson},
		{res(NeedsPerson, Failed, NeedsRestart), exit.Failed},
	}
	for _, c := range cases {
		if got := Exit(c.results); got != c.code {
			t.Errorf("%v: exit %d, want %d", c.results, got, c.code)
		}
	}
}

func TestFixIsCommand(t *testing.T) {
	for _, fix := range []string{"rigz setup core", "brew install bash", "git config --global user.name 'Name, Your' && git config --global user.email 'you@example.com'", `echo "a, b"`} {
		if !FixIsCommand(fix) {
			t.Errorf("FixIsCommand(%q) = false", fix)
		}
	}
	for _, fix := range []string{"", "  ", "move the file, then: rigz setup core", "rigz sec distrust, then: rigz sec audit -t", "brew install rigz, or put the folder on PATH"} {
		if FixIsCommand(fix) {
			t.Errorf("FixIsCommand(%q) = true", fix)
		}
	}
}
