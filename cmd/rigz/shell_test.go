package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/exit"
)

func TestShellInit(t *testing.T) {
	dir := fakeRoot(t)
	core := filepath.Join(dir, "modules", "core", "shell", "init.zsh")
	line := "[[ -r '" + core + "' ]] && source '" + core + "'\n"
	parses := func([]string) error { return nil }
	broken := func([]string) error { return errors.New("parse error") }
	cases := []struct {
		name string
		vars map[string]string
		zsh  func([]string) error
		want string
		not  string
	}{
		{"one guarded line for the core file", nil, parses, line, "left out"},
		{"no zsh on the machine: the line is printed", nil, nil, line, "left out"},
		{"a file that does not parse gets no line", nil, broken, "# rigz: core left out: it does not parse", "source"},
		{"RIGZ_SHELL_SKIP leaves a file out", map[string]string{"RIGZ_SHELL_SKIP": "other,core"}, parses, "# rigz: core left out: named in RIGZ_SHELL_SKIP", "source"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			vars := map[string]string{"RIGZ_ROOT": dir}
			for k, v := range c.vars {
				vars[k] = v
			}
			zshAnswer = c.zsh
			defer func() { zshAnswer = nil }()
			got := invoke(vars, nil, "shell", "init", "zsh")
			if got.code != exit.OK || got.stderr != "" {
				t.Fatalf("code %d, stderr %q", got.code, got.stderr)
			}
			if !strings.Contains(got.stdout, c.want) || strings.Contains(got.stdout, c.not) {
				t.Errorf("stdout:\n%s\nwant %q and not %q", got.stdout, c.want, c.not)
			}
			// Every line is a comment or a guarded source line: nothing else reaches eval.
			for _, l := range strings.Split(strings.TrimSpace(got.stdout), "\n") {
				if !strings.HasPrefix(l, "#") && !strings.HasPrefix(l, "[[ -r '") {
					t.Errorf("a line that is neither a comment nor a guarded source: %q", l)
				}
			}
		})
	}
}

// A module without shell code gets no line, and a second module with a file
// comes after the core module.
func TestShellInitModules(t *testing.T) {
	dir := fakeRoot(t)
	got := invoke(map[string]string{"RIGZ_ROOT": dir}, nil, "shell", "init", "zsh")
	if got.code != exit.OK || strings.Count(got.stdout, "source ") != 1 || strings.Contains(got.stdout, "tool-git") {
		t.Errorf("one file: code %d, stdout %q", got.code, got.stdout)
	}
	for _, id := range []string{"apps", "tool-git"} {
		path := filepath.Join(dir, "modules", id, "shell", "init.zsh")
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	got = invoke(map[string]string{"RIGZ_ROOT": dir}, nil, "shell", "init", "zsh")
	core := strings.Index(got.stdout, filepath.Join("modules", "core", "shell"))
	apps := strings.Index(got.stdout, filepath.Join("modules", "apps", "shell"))
	git := strings.Index(got.stdout, filepath.Join("modules", "tool-git", "shell"))
	if got.code != exit.OK || core < 0 || apps < core || git < apps {
		t.Errorf("order: code %d, stdout %q", got.code, got.stdout)
	}
	got = invoke(map[string]string{"RIGZ_ROOT": dir, "RIGZ_SHELL_SKIP": "tool-git"}, nil, "shell", "init", "zsh")
	if !strings.Contains(got.stdout, "# rigz: tool-git left out: named in RIGZ_SHELL_SKIP") || strings.Count(got.stdout, "source ") != 2 {
		t.Errorf("skip of one module: stdout %q", got.stdout)
	}
}

// A path with a quote or a space must stay one word of data in the startup file.
func TestShellQuote(t *testing.T) {
	cases := map[string]string{
		"/plain/path":        "'/plain/path'",
		"/with space/x":      "'/with space/x'",
		"/it's/x":            `'/it'\''s/x'`,
		"/a$(touch pwned)/x": "'/a$(touch pwned)/x'",
	}
	for in, want := range cases {
		if got := shellQuote(in); got != want {
			t.Errorf("shellQuote(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestShellInitTime(t *testing.T) {
	dir := fakeRoot(t)
	zshAnswer = func([]string) error { return nil }
	defer func() { zshAnswer = nil }()
	got := invoke(map[string]string{"RIGZ_ROOT": dir}, nil, "shell", "init", "zsh", "--time")
	if got.code != exit.OK || !strings.Contains(got.stdout, "core") || !strings.Contains(got.stdout, " ms") {
		t.Errorf("code %d, stdout %q", got.code, got.stdout)
	}
	if strings.Contains(got.stdout, "source") {
		t.Errorf("--time prints code for eval: %q", got.stdout)
	}
}

// bash gets the completion and nothing else: the shell code of the modules is
// code for zsh.
func TestShellInitBash(t *testing.T) {
	dir := fakeRoot(t)
	state := t.TempDir()
	got := invoke(map[string]string{"RIGZ_ROOT": dir, "XDG_STATE_HOME": state}, nil, "shell", "init", "bash")
	file := filepath.Join(state, "rigz", "completion", "rigz.bash")
	if got.code != exit.OK || !strings.Contains(got.stdout, "&& source '"+file+"'") {
		t.Fatalf("code %d, stdout %q, stderr %q", got.code, got.stdout, got.stderr)
	}
	if strings.Contains(got.stdout, "init.zsh") || strings.Contains(got.stdout, "compdef") {
		t.Errorf("bash gets code for zsh: %q", got.stdout)
	}
	code, err := os.ReadFile(file)
	if err != nil || !strings.Contains(string(code), "complete -F _rigz_complete rigz\n") || !strings.Contains(string(code), "rigz __complete $mode -- ") {
		t.Errorf("the completion file: %v\n%s", err, code)
	}
}

func TestShellErrors(t *testing.T) {
	dir := fakeRoot(t)
	withRoot := map[string]string{"RIGZ_ROOT": dir}
	cases := []struct {
		name   string
		vars   map[string]string
		args   []string
		code   int
		stderr string
	}{
		{"no sub-command", withRoot, []string{"shell"}, exit.Usage, "shell has one command"},
		{"an unknown sub-command", withRoot, []string{"shell", "nope", "zsh"}, exit.Usage, "shell has one command"},
		{"no shell name", withRoot, []string{"shell", "init"}, exit.Usage, "Usage: rigz shell init zsh"},
		{"another shell", withRoot, []string{"shell", "init", "fish"}, exit.Usage, "knows zsh and bash"},
		{"a flag for bash", withRoot, []string{"shell", "init", "bash", "--time"}, exit.Usage, "bash gets the completion only"},
		{"an unknown flag", withRoot, []string{"shell", "init", "zsh", "--nope"}, exit.Usage, `unknown flag "--nope"`},
		{"no root", nil, []string{"shell", "init", "zsh"}, exit.Refused, "adds nothing to this shell"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := invoke(c.vars, nil, c.args...)
			if got.code != c.code || !strings.Contains(got.stderr, c.stderr) {
				t.Errorf("code %d, stderr %q; want %d and %q", got.code, got.stderr, c.code, c.stderr)
			}
			// The startup file evaluates stdout: on an error it must be empty.
			if got.stdout != "" {
				t.Errorf("stdout %q on an error", got.stdout)
			}
		})
	}
}

// The shell gets the code of the enabled modules only: not that of a module
// for the other system, and not that of a module that the local file disables.
func TestShellInitSkipsDisabledModules(t *testing.T) {
	dir := fakeRoot(t)
	for _, id := range []string{"tool-wsl", "tool-git", "apps"} {
		if err := os.MkdirAll(filepath.Join(dir, "modules", id, "shell"), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "modules", id, "shell", "init.zsh"), nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	// The manifest of the fake tool-wsl has the system on its command; a module needs it at the top.
	if err := os.WriteFile(filepath.Join(dir, "modules/tool-wsl/module.json"), []byte(`{"id": "tool-wsl", "os": ["linux"], "groups": {}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	home := t.TempDir()
	if err := os.MkdirAll(filepath.Join(home, ".config/rigz"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, ".config/rigz/config.json"), []byte(`{"schema": 1, "modules": {"disabled": ["apps"]}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	got := invoke(map[string]string{"RIGZ_ROOT": dir, "RIGZ_PLATFORM_OS": "macos", "HOME": home}, nil, "shell", "init", "zsh")
	if got.code != exit.OK || !strings.Contains(got.stdout, "modules/tool-git/shell/init.zsh") || !strings.Contains(got.stdout, "modules/core/shell/init.zsh") {
		t.Fatalf("code %d\n%s", got.code, got.stdout)
	}
	if strings.Contains(got.stdout, "tool-wsl") || strings.Contains(got.stdout, "modules/apps/") {
		t.Errorf("a disabled module has a line:\n%s", got.stdout)
	}
}

// A folder of an overlay without a manifest is no module: the screen that
// approves the overlay lists the modules, so the shell code of such a folder
// was never shown to the person and gets no line.
func TestShellInitLeavesOutAFolderThatIsNoModule(t *testing.T) {
	_, vars := hookRoot(t, nil)
	src := overlayDir(t, vars)
	put(t, src, "modules/corp-a/shell/init.zsh", "")
	put(t, src, "modules/hidden/shell/init.zsh", "")
	person(t, "y\n")
	if c := invoke(vars, nil, "overlay", "add", src, "--dev", "--name", "mine"); c.code != 0 {
		t.Fatalf("add: exit %d\n%s%s", c.code, c.stdout, c.stderr)
	} else if strings.Contains(c.stdout, "hidden") {
		t.Fatalf("the screen names the folder, so this test proves nothing:\n%s", c.stdout)
	}
	got := invoke(vars, nil, "shell", "init", "zsh")
	if got.code != exit.OK || !strings.Contains(got.stdout, "modules/corp-a/shell/init.zsh") {
		t.Fatalf("code %d, and the module of the overlay has no line:\n%s%s", got.code, got.stdout, got.stderr)
	}
	if strings.Contains(got.stdout, "hidden") {
		t.Errorf("a folder without a manifest has a line:\n%s", got.stdout)
	}
}
