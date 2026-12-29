package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/overlay"
)

// overlayDir writes an overlay with one module: a command, a check hook and an
// uninstall hook that write to the trace of the test.
func overlayDir(t *testing.T, vars map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	put(t, dir, "modules/corp-a/a.sh", "echo a")
	put(t, dir, "modules/corp-a/hooks/check.sh", tracing(vars, ""))
	put(t, dir, "modules/corp-a/hooks/uninstall.sh", tracing(vars, ""))
	manifest := `{"id": "corp-a", "groups": {"corp": {"title": "Corporate", "commands": {"a": {"desc": "the a"}}}}}`
	if err := os.WriteFile(filepath.Join(dir, "modules/corp-a/module.json"), []byte(manifest), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir
}

// person sets what the person at the terminal types, until the test ends.
func person(t *testing.T, typed string) {
	t.Helper()
	terminal, answers = true, typed
	t.Cleanup(func() { terminal, answers = false, "" })
}

func registered(t *testing.T, vars map[string]string) []overlay.Entry {
	t.Helper()
	list, err := overlay.Load(filepath.Join(vars["HOME"], ".config", "rigz"))
	if err != nil {
		t.Fatal(err)
	}
	return list.Overlays
}

// add shows what the overlay brings and registers it only after a person said
// yes at a terminal. No flag answers for the person.
func TestOverlayAdd(t *testing.T) {
	_, vars := hookRoot(t, nil)
	src := overlayDir(t, vars)

	c := invoke(vars, nil, "overlay", "add", src, "--name", "corp")
	if c.code != 3 || !strings.Contains(c.stderr, "Nobody can answer here") || len(registered(t, vars)) != 0 {
		t.Fatalf("without a terminal: exit %d, %s", c.code, c.stderr)
	}
	for _, want := range []string{"The overlay corp, from " + src, "Modules:\n    corp-a", "corp a", "corp-a:check", "corp-a:uninstall", "Read them before you say yes"} {
		if !strings.Contains(c.stdout, want) {
			t.Errorf("the summary lacks %q:\n%s", want, c.stdout)
		}
	}
	if c := invoke(vars, nil, "overlay", "add", src, "--name", "corp", "--yes"); c.code != 2 {
		t.Errorf("add took --yes: exit %d", c.code)
	}
	person(t, "n\n")
	if c := invoke(vars, nil, "overlay", "add", src, "--name", "corp"); c.code != 4 || len(registered(t, vars)) != 0 {
		t.Fatalf("the person said no: exit %d", c.code)
	}
	store := filepath.Join(vars["HOME"], ".config", "rigz", "overlays")
	if left, _ := os.ReadDir(store); len(left) != 0 {
		t.Errorf("a refused overlay left %d entries in the store", len(left))
	}

	person(t, "y\n")
	if c := invoke(vars, nil, "overlay", "add", src, "--name", "corp"); c.code != 0 || !strings.Contains(c.stdout, "Registered corp") {
		t.Fatalf("add: exit %d, %s%s", c.code, c.stdout, c.stderr)
	}
	list := registered(t, vars)
	if len(list) != 1 || list[0].Path != filepath.Join(store, "corp") || list[0].Hash == "" || list[0].Origin != src || list[0].Approved.Hooks[0] != "corp-a:check" {
		t.Fatalf("registered: %+v", list)
	}
	// The command runs from the copy, not from the folder that was given.
	c = invoke(vars, nil, "corp", "a")
	if len(c.argv) != 2 || c.argv[1] != filepath.Join(store, "corp", "modules", "corp-a", "a.sh") {
		t.Fatalf("corp a ran %v (%s)", c.argv, c.stderr)
	}
	env := strings.Join(c.environ, "\n")
	for _, want := range []string{"RIGZ_MODULE_ID=corp-a", "RIGZ_MODULE_SOURCE=corp", "corp-a\t" + filepath.Join(store, "corp", "modules", "corp-a")} {
		if !strings.Contains(env, want) {
			t.Errorf("the environment of the script lacks %q", want)
		}
	}
	if c := invoke(vars, nil, "module", "list"); !strings.Contains(c.stdout, "[overlay corp]") {
		t.Errorf("module list does not mark the overlay:\n%s", c.stdout)
	}
	if c := invoke(vars, nil, "--help"); !strings.Contains(c.stdout, "Corporate") {
		t.Errorf("the usage lacks the group of the overlay:\n%s", c.stdout)
	}
	if c := invoke(vars, nil, "doctor", "corp-a"); c.code != 0 || trace(t, vars) != "corp-a:check" {
		t.Errorf("doctor: exit %d, trace %q, %s", c.code, trace(t, vars), c.stdout)
	}
	if c := invoke(vars, nil, "overlay", "add", src, "--name", "corp"); c.code != 4 || !strings.Contains(c.stderr, "is registered") {
		t.Errorf("a second add with the name: exit %d, %s", c.code, c.stderr)
	}
	for _, bad := range [][]string{
		{"overlay", "add", "/no/such/folder"},
		{"overlay", "add", src, "--name", "core"},
		{"overlay", "add", src, "--name", "Bad Name"},
		{"overlay", "add", src, "--ref", "main"},
		{"overlay", "add", "https://example.com/x.git", "--dev"},
		{"overlay", "add", "https://example.com/x.git", "--ref", "-x"},
		{"overlay", "add"},
		{"overlay", "nope"},
		{"overlay", "update"},
	} {
		if c := invoke(vars, nil, bad...); c.code != 2 {
			t.Errorf("%v: exit %d, want 2 (%s)", bad, c.code, c.stderr)
		}
	}
}

// The approval is for a content. An overlay whose files differ is left out,
// with every module of it, until "overlay update" has taken the origin again.
func TestOverlayChangedAndUpdate(t *testing.T) {
	_, vars := hookRoot(t, nil)
	src := overlayDir(t, vars)
	person(t, "y\n")
	if c := invoke(vars, nil, "overlay", "add", src, "--name", "corp"); c.code != 0 {
		t.Fatal(c.stderr)
	}
	copyDir := registered(t, vars)[0].Path
	put(t, copyDir, "modules/corp-a/a.sh", "echo changed by somebody")

	c := invoke(vars, nil, "corp", "a")
	if c.code != 2 || c.argv != nil || !strings.Contains(c.stderr, "the overlay corp is left out: changed since approval") {
		t.Fatalf("a changed overlay ran: exit %d argv %v\n%s", c.code, c.argv, c.stderr)
	}
	if c := invoke(vars, nil, "module", "list"); !strings.Contains(c.stdout, "corp-a") || !strings.Contains(c.stdout, "disabled: the overlay corp is left out") {
		t.Errorf("module list:\n%s", c.stdout)
	}
	if c := invoke(vars, nil, "overlay", "list"); !strings.Contains(c.stdout, "left out: changed since approval") {
		t.Errorf("overlay list:\n%s", c.stdout)
	}
	if c := invoke(vars, nil, "doctor"); strings.Contains(trace(t, vars), "corp-a") {
		t.Errorf("doctor ran a hook of a changed overlay: %s", c.stdout)
	}
	// The origin has the approved content: update puts it back and asks nothing.
	terminal = false
	if c := invoke(vars, nil, "overlay", "update", "corp"); c.code != 0 || !strings.Contains(c.stdout, "differs from what was approved") {
		t.Fatalf("update: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	if c := invoke(vars, nil, "corp", "a"); c.argv == nil {
		t.Fatalf("after the update the command does not run: %s", c.stderr)
	}
	if c := invoke(vars, nil, "overlay", "update", "corp"); c.code != 0 || !strings.Contains(c.stdout, "up to date") {
		t.Errorf("a second update: %s", c.stdout)
	}

	// New content without a new right: taken without a question.
	put(t, src, "modules/corp-a/a.sh", "echo a, second version")
	if c := invoke(vars, nil, "overlay", "update", "corp"); c.code != 0 || !strings.Contains(c.stdout, "Updated corp") {
		t.Fatalf("update with a changed script: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	// A new hook needs a person.
	put(t, src, "modules/corp-a/hooks/install.sh", "true")
	before := registered(t, vars)[0].Hash
	c = invoke(vars, nil, "overlay", "update", "corp")
	if c.code != 3 || !strings.Contains(c.stdout, "corp-a:install") || registered(t, vars)[0].Hash != before {
		t.Fatalf("a new hook without a terminal: exit %d\n%s", c.code, c.stdout)
	}
	if _, err := os.Stat(filepath.Join(copyDir, "modules/corp-a/hooks/install.sh")); err == nil {
		t.Error("the copy has the hook that nobody approved")
	}
	person(t, "y\n")
	if c := invoke(vars, nil, "overlay", "update", "corp"); c.code != 0 {
		t.Fatalf("approved update: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	if e := registered(t, vars)[0]; e.Hash == before || !strings.Contains(strings.Join(e.Approved.Hooks, " "), "corp-a:install") {
		t.Errorf("after the approval: %+v", e)
	}
}

// remove runs the uninstall hooks, then forgets the overlay and its copy. A
// failed hook keeps the overlay, unless --force is given.
func TestOverlayRemove(t *testing.T) {
	_, vars := hookRoot(t, nil)
	src := overlayDir(t, vars)
	put(t, src, "modules/corp-a/hooks/uninstall.sh", tracing(vars, "exit 1"))
	person(t, "y\n")
	if c := invoke(vars, nil, "overlay", "add", src, "--name", "corp"); c.code != 0 {
		t.Fatal(c.stderr)
	}
	copyDir := registered(t, vars)[0].Path
	terminal = false
	if c := invoke(vars, nil, "overlay", "remove", "corp"); c.code != 3 {
		t.Errorf("remove without a terminal and without --yes: exit %d", c.code)
	}
	if c := invoke(vars, nil, "overlay", "remove", "corp", "-n"); c.code != 0 || !strings.Contains(c.stdout, "would forget") || trace(t, vars) != "" {
		t.Errorf("dry run: exit %d, trace %q\n%s", c.code, trace(t, vars), c.stdout)
	}
	c := invoke(vars, nil, "overlay", "remove", "corp", "-y")
	if c.code != 1 || len(registered(t, vars)) != 1 || !strings.Contains(c.stderr, "stays registered") || trace(t, vars) != "corp-a:uninstall" {
		t.Fatalf("a failed hook: exit %d, trace %q\n%s", c.code, trace(t, vars), c.stderr)
	}
	c = invoke(vars, nil, "overlay", "remove", "corp", "-y", "--force")
	if c.code != 0 || len(registered(t, vars)) != 0 || !strings.Contains(c.stdout, "Left behind") {
		t.Fatalf("--force: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	if _, err := os.Stat(copyDir); err == nil {
		t.Error("the copy is still there")
	}
	if _, err := os.Stat(src); err != nil {
		t.Error("remove deleted the origin")
	}
	if c := invoke(vars, nil, "corp", "a"); c.code != 2 {
		t.Errorf("the command of a removed overlay: exit %d", c.code)
	}
	if c := invoke(vars, nil, "overlay", "remove", "corp", "-y"); c.code != 2 {
		t.Errorf("remove of an unknown overlay: exit %d", c.code)
	}
}

// With --dev rigz reads the folder of the author: no copy, no hash, and remove
// never deletes the folder.
func TestOverlayDev(t *testing.T) {
	_, vars := hookRoot(t, nil)
	src := overlayDir(t, vars)
	person(t, "y\n")
	c := invoke(vars, nil, "overlay", "add", src, "--dev", "--name", "mine")
	if c.code != 0 || !strings.Contains(c.stdout, "Every later change of it runs without a question") {
		t.Fatalf("add --dev: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	e := registered(t, vars)[0]
	if !e.Dev || e.Path != src || e.Hash != "" {
		t.Fatalf("registered: %+v", e)
	}
	put(t, src, "modules/corp-a/a.sh", "echo edited")
	if c := invoke(vars, nil, "corp", "a"); c.argv == nil || c.argv[1] != filepath.Join(src, "modules/corp-a/a.sh") {
		t.Fatalf("the edited script does not run: %s", c.stderr)
	}
	if c := invoke(vars, nil, "doctor"); !strings.Contains(c.stdout, "its content is not checked") {
		t.Errorf("doctor does not name the folder of an author:\n%s", c.stdout)
	}
	var doc struct {
		Overlays []struct {
			Name    string
			InUse   bool
			Modules []string
		}
	}
	c = invoke(vars, nil, "overlay", "list", "-j")
	if err := json.Unmarshal([]byte(c.stdout), &doc); err != nil || len(doc.Overlays) != 1 || !doc.Overlays[0].InUse || doc.Overlays[0].Modules[0] != "corp-a" {
		t.Errorf("overlay list -j: %v\n%s", err, c.stdout)
	}
	if c := invoke(vars, nil, "overlay", "remove", e.Name, "-y"); c.code != 0 {
		t.Fatalf("remove: exit %d %s", c.code, c.stderr)
	}
	if _, err := os.Stat(filepath.Join(src, "modules")); err != nil {
		t.Error("remove deleted the folder of the author")
	}
}

// A git address is pinned to the commit it names at the moment of the add,
// and only "overlay update" moves the pin.
func TestOverlayGit(t *testing.T) {
	gitPath, err := exec.LookPath("git")
	if err != nil {
		t.Skip("no git on this machine")
	}
	_, vars := hookRoot(t, nil)
	src := overlayDir(t, vars)
	run := func(args ...string) string {
		t.Helper()
		cmd := exec.Command(gitPath, append([]string{"-C", src, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"}, args...)...)
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
		return strings.TrimSpace(string(out))
	}
	run("init", "-q", "-b", "main")
	run("add", "-A")
	run("commit", "-q", "-m", "one")
	first := run("rev-parse", "HEAD")
	captureAnswer = func(argv, environ []string) ([]byte, int, error) {
		cmd := exec.Command(gitPath, argv[1:]...)
		out, err := cmd.Output()
		if _, ok := err.(*exec.ExitError); ok {
			return out, cmd.ProcessState.ExitCode(), nil
		}
		return out, 0, err
	}
	t.Cleanup(func() { captureAnswer = nil })
	person(t, "y\n")
	address := "file://" + src
	c := invoke(vars, nil, "overlay", "add", address, "--name", "corp")
	if c.code != 0 || !strings.Contains(c.stdout, "at commit "+first) {
		t.Fatalf("add: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	e := registered(t, vars)[0]
	if !e.Git || e.Commit != first || e.Origin != address {
		t.Fatalf("registered: %+v", e)
	}
	put(t, src, "modules/corp-a/a.sh", "echo second")
	run("commit", "-q", "-am", "two")
	second := run("rev-parse", "HEAD")
	// A new commit of the origin changes nothing until the update.
	if c := invoke(vars, nil, "corp", "a"); c.argv == nil {
		t.Fatalf("the pinned overlay does not run: %s", c.stderr)
	}
	if data, _ := os.ReadFile(filepath.Join(e.Path, "modules/corp-a/a.sh")); strings.Contains(string(data), "second") {
		t.Error("the copy moved without an update")
	}
	c = invoke(vars, nil, "overlay", "update", "corp")
	if c.code != 0 || !strings.Contains(c.stdout, first+" -> "+second) || !strings.Contains(c.stdout, "two") {
		t.Fatalf("update: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	if e := registered(t, vars)[0]; e.Commit != second {
		t.Errorf("the pin is %s, want %s", e.Commit, second)
	}
	// A commit by its hash, and a ref that the origin does not have.
	if c := invoke(vars, nil, "overlay", "add", address, "--name", "old", "--ref", first); c.code != 0 || registered(t, vars)[1].Commit != first {
		t.Errorf("add --ref <commit>: exit %d %s", c.code, c.stderr)
	}
	if c := invoke(vars, nil, "overlay", "add", address, "--name", "none", "--ref", "no-such-branch"); c.code != 1 || !strings.Contains(c.stderr, "no branch, tag or commit") {
		t.Errorf("add --ref of nothing: exit %d %s", c.code, c.stderr)
	}
}
