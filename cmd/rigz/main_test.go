package main

import (
	"bytes"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
	"time"

	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/fetch"
)

// The manifests of the fake root: a group takes its title from the core module,
// and the tool group has commands of three modules.
const (
	coreManifest = `{"id": "core", "groups": {
  "core": {"title": "Core", "commands": {"doctor": {"desc": "check the machine"}}},
  "apps": {"title": "Apps", "desc": "desktop apps"},
  "tool": {"title": "Tools", "desc": "developer tools"}}}`
	appsManifest = `{"id": "apps", "groups": {"apps": {"commands": {"list": {"desc": "list apps"}}}}}`
	gitManifest  = `{"id": "tool-git", "groups": {"tool": {"commands": {
    "git": {"desc": "git helper"},
    "gone": {"desc": "has no script"}}}}}`
	wslManifest    = `{"id": "tool-wsl", "groups": {"tool": {"commands": {"wsl": {"desc": "wsl settings", "os": ["linux"]}}}}}`
	vscodeManifest = `{"id": "tool-vscode", "groups": {"tool": {"commands": {
    "vscode": {"systems": {"linux": {"desc": "code on wsl"}, "macos": {"desc": "code on mac"}}}}}}}`
)

// fakeRoot builds a root with five modules and empty scripts.
func fakeRoot(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	files := map[string]string{
		"modules/core/module.json":        coreManifest,
		"modules/core/shell/init.zsh":     "",
		"modules/core/doctor.sh":          "",
		"modules/apps/module.json":        appsManifest,
		"modules/apps/list.sh":            "",
		"modules/tool-git/module.json":    gitManifest,
		"modules/tool-git/git.sh":         "",
		"modules/tool-wsl/module.json":    wslManifest,
		"modules/tool-wsl/wsl.sh":         "",
		"modules/tool-vscode/module.json": vscodeManifest,
		"modules/tool-vscode/vscode.sh":   "",
	}
	for name, content := range files {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

// call is one run of rigz with a fake outside world.
type call struct {
	code           int
	stdout, stderr string
	// path, argv and environ are what rigz would have run; argv is nil when it ran nothing.
	path          string
	argv, environ []string
	// dir is the folder that rigz changed to, or "".
	dir string
}

// programs is what the fake PATH holds; a test sets it and resets it.
var programs = map[string]string{}

// testCore is what the binary holds in a test; nil is a binary without modules.
var testCore fs.FS

// What a test sets and resets: whether a terminal is there and what the person
// types, the user that rigz runs as, how a program on the terminal exits, and
// the programs that rigz ran there.
var (
	// bashPath is the bash that rigz finds; a test of the hooks sets a real one.
	bashPath     = "/fake/bash"
	terminal     bool
	answers      string
	euid         = 501
	attachedCode int
	attached     [][]string
)

// testClient is the HTTP client of "rigz pkg"; a test sets it and resets it.
var testClient fetch.Client

// testSelf is the path of the binary; a test sets it and resets it.
var testSelf = "/fake/rigz"

// attachedAnswer and captureAnswer stand in for a program that rigz starts and
// waits for; a test sets them and resets them.
var (
	attachedAnswer func(argv, environ []string) (int, error)
	captureAnswer  func(argv, environ []string) ([]byte, int, error)
)

// zshAnswer is how the fake zsh answers a run; a test sets it and resets it.
var zshAnswer func(args []string) error

func invoke(vars map[string]string, bashErr error, args ...string) call {
	var out, errOut bytes.Buffer
	var c call
	e := env{
		stdout: &out,
		stderr: &errOut,
		getenv: func(k string) string {
			if v, ok := vars[k]; ok || k != "HOME" {
				return v
			}
			// The state and the configuration of rigz are below HOME.
			return "/home/u"
		},
		stdin:      strings.NewReader(answers),
		self:       testSelf,
		isTerminal: func() bool { return terminal },
		euid:       func() int { return euid },
		runAttached: func(argv, environ []string) (int, error) {
			attached = append(attached, argv)
			if attachedAnswer != nil {
				return attachedAnswer(argv, environ)
			}
			return attachedCode, nil
		},
		runCapture: func(argv, environ []string) ([]byte, int, error) {
			if captureAnswer == nil {
				return nil, 0, errNoProgram
			}
			return captureAnswer(argv, environ)
		},
		core:       testCore,
		httpClient: testClient,
		lookPath: func(name string) (string, error) {
			if path, ok := programs[name]; ok {
				return path, nil
			}
			return "", errors.New("not found")
		},
		chdir:   func(dir string) error { c.dir = dir; return nil },
		now:     func() time.Time { return time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC) },
		environ: func() []string { return []string{"HOME=/home/u", "RIGZ_ROOT=stale", "RIGZ_LIB=stale"} },
		findBash: func() (string, error) {
			if bashErr != nil {
				return "", bashErr
			}
			return bashPath, nil
		},
		exec: func(path string, argv, environ []string) error {
			c.path, c.argv, c.environ = path, argv, environ
			return errors.New("the fake exec returns")
		},
		// zsh is absent unless a test says how it answers.
		runQuiet: func(name string, args ...string) error {
			if zshAnswer == nil {
				return errNoProgram
			}
			return zshAnswer(args)
		},
	}
	c.code = run(args, e)
	c.stdout, c.stderr = out.String(), errOut.String()
	return c
}

func TestHelpAndVersion(t *testing.T) {
	cases := []struct {
		name   string
		args   []string
		stdout string
	}{
		{"no arguments prints the usage", nil, "Usage:"},
		{"--help", []string{"--help"}, "Exit codes:"},
		{"-h", []string{"-h"}, "Usage:"},
		{"help", []string{"help"}, "Usage:"},
		{"--version", []string{"--version"}, "rigz dev\n"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			// No root: help and the version must work on a machine that is not set up.
			got := invoke(nil, nil, c.args...)
			if got.code != exit.OK || !strings.Contains(got.stdout, c.stdout) || got.stderr != "" {
				t.Errorf("code %d, stdout %q, stderr %q", got.code, got.stdout, got.stderr)
			}
		})
	}
}

func TestHelpListsCommandsOfThisSystem(t *testing.T) {
	dir := fakeRoot(t)
	got := invoke(map[string]string{"RIGZ_ROOT": dir, "RIGZ_PLATFORM_OS": "macos"}, nil, "--help")
	for _, want := range []string{"doctor", "check the machine", "tool", "Tools", "apps"} {
		if !strings.Contains(got.stdout, want) {
			t.Errorf("the help does not contain %q:\n%s", want, got.stdout)
		}
	}
	if strings.Contains(got.stdout, "  core ") {
		t.Errorf("the help lists core as a group:\n%s", got.stdout)
	}
}

func TestGroupHelp(t *testing.T) {
	dir := fakeRoot(t)
	for _, args := range [][]string{{"tool"}, {"tool", "-h"}, {"tool", "--help"}} {
		got := invoke(map[string]string{"RIGZ_ROOT": dir, "RIGZ_PLATFORM_OS": "macos"}, nil, args...)
		if got.code != exit.OK || got.argv != nil {
			t.Fatalf("%v: code %d, ran %v", args, got.code, got.argv)
		}
		if !strings.Contains(got.stdout, "git helper") || !strings.Contains(got.stdout, "code on mac") {
			t.Errorf("%v: commands missing:\n%s", args, got.stdout)
		}
		if strings.Contains(got.stdout, "wsl") {
			t.Errorf("%v: lists a command of the other system:\n%s", args, got.stdout)
		}
	}
}

func TestRunsTheScript(t *testing.T) {
	dir := fakeRoot(t)
	vars := map[string]string{"RIGZ_ROOT": dir, "RIGZ_PLATFORM_OS": "linux"}
	cases := []struct {
		name string
		args []string
		argv []string
	}{
		{"a command of a group", []string{"tool", "git", "-x", "status"}, []string{"/fake/bash", filepath.Join(dir, "modules/tool-git/git.sh"), "-x", "status"}},
		{"a core command has no group word", []string{"doctor", "-s"}, []string{"/fake/bash", filepath.Join(dir, "modules/core/doctor.sh"), "-s"}},
		{"a command of a group that is one module", []string{"apps", "list", "-c", "dev"}, []string{"/fake/bash", filepath.Join(dir, "modules/apps/list.sh"), "-c", "dev"}},
		{"a command of this system only", []string{"tool", "wsl"}, []string{"/fake/bash", filepath.Join(dir, "modules/tool-wsl/wsl.sh")}},
		{"the help flag of a command goes to its script", []string{"tool", "git", "-h"}, []string{"/fake/bash", filepath.Join(dir, "modules/tool-git/git.sh"), "-h"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := invoke(vars, nil, c.args...)
			if got.path != "/fake/bash" || strings.Join(got.argv, "\x00") != strings.Join(c.argv, "\x00") {
				t.Errorf("ran %q %q, want %q", got.path, got.argv, c.argv)
			}
			env := strings.Join(got.environ, "\n")
			for _, want := range []string{"HOME=/home/u", "RIGZ_ROOT=" + dir, "RIGZ_LIB=" + filepath.Join(dir, "lib")} {
				if !strings.Contains(env, want) {
					t.Errorf("the environment lacks %q:\n%s", want, env)
				}
			}
			if strings.Contains(env, "stale") {
				t.Errorf("the environment keeps a stale path:\n%s", env)
			}
		})
	}
}

func TestRefusalsAndUsageErrors(t *testing.T) {
	dir := fakeRoot(t)
	mac := map[string]string{"RIGZ_ROOT": dir, "RIGZ_PLATFORM_OS": "macos"}
	cases := []struct {
		name    string
		vars    map[string]string
		bashErr error
		args    []string
		code    int
		stderr  string
	}{
		{"no root", nil, nil, []string{"doctor"}, exit.Refused, "RIGZ_ROOT is not set"},
		{"a root that is no checkout", map[string]string{"RIGZ_ROOT": t.TempDir()}, nil, []string{"doctor"}, exit.Refused, "not a checkout"},
		{"an unknown command", mac, nil, []string{"nope"}, exit.Usage, `unknown command "nope"`},
		{"an unknown flag", mac, nil, []string{"--nope"}, exit.Usage, `unknown command "--nope"`},
		{"core is not a group word", mac, nil, []string{"core", "doctor"}, exit.Usage, `unknown command "core"`},
		{"an unknown command of a group", mac, nil, []string{"tool", "nope"}, exit.Usage, `unknown command "nope" in group "tool"`},
		{"a command of the other system", mac, nil, []string{"tool", "wsl"}, exit.Usage, "runs on linux only"},
		{"a command without its script", mac, nil, []string{"tool", "gone"}, exit.Failed, "is missing"},
		{"no bash 5", mac, errors.New("none"), []string{"tool", "git"}, exit.Refused, "brew install bash"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := invoke(c.vars, c.bashErr, c.args...)
			if got.code != c.code || !strings.Contains(got.stderr, c.stderr) {
				t.Errorf("code %d, stderr %q; want %d and %q", got.code, got.stderr, c.code, c.stderr)
			}
			if got.stdout != "" || got.argv != nil {
				t.Errorf("stdout %q, ran %v; want neither on an error", got.stdout, got.argv)
			}
		})
	}
}

// The usage text states the exit codes; it must name every code of the contract.
func TestUsageNamesEveryExitCode(t *testing.T) {
	for _, code := range []string{"0  ", "1  ", "2  ", "3  ", "4  ", "5  "} {
		if !strings.Contains(usage, "\n  "+code) {
			t.Errorf("the usage does not list exit code %s", strings.TrimSpace(code))
		}
	}
}

// Without RIGZ_ROOT, rigz runs the modules that the binary holds: it unpacks
// them below the state directory, runs the script there, and restores a file
// that somebody changed before the next run.
func TestRootFromTheBinary(t *testing.T) {
	testCore = fstest.MapFS{
		"modules/core/module.json": {Data: []byte(coreManifest)},
		"modules/core/doctor.sh":   {Data: []byte("#!/usr/bin/env bash\necho doctor\n")},
		"lib/common.sh":            {Data: []byte("# shellcheck shell=bash\n")},
	}
	defer func() { testCore = nil }()
	state := t.TempDir()
	vars := map[string]string{"XDG_STATE_HOME": state, "HOME": "/home/u"}

	got := invoke(vars, nil, "doctor", "-s")
	if got.code != exit.Failed || len(got.argv) != 3 {
		t.Fatalf("code %d argv %v stderr %q", got.code, got.argv, got.stderr)
	}
	script := got.argv[1]
	rootDir := filepath.Dir(filepath.Dir(filepath.Dir(script)))
	if filepath.Dir(rootDir) != filepath.Join(state, "rigz", "root") {
		t.Errorf("the script %q is not below the state directory", script)
	}
	if strings.Contains(got.stderr, "checkout") {
		t.Errorf("a run from the binary names a checkout: %q", got.stderr)
	}
	found := false
	for _, kv := range got.environ {
		if kv == "RIGZ_ROOT="+rootDir {
			found = true
		}
	}
	if !found {
		t.Errorf("the script does not get RIGZ_ROOT=%s: %v", rootDir, got.environ)
	}

	if err := os.WriteFile(script, []byte("#!/usr/bin/env bash\necho changed\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	got = invoke(vars, nil, "doctor")
	if !strings.Contains(got.stderr, "modules/core/doctor.sh was changed and is restored") {
		t.Errorf("stderr %q", got.stderr)
	}
	if data, _ := os.ReadFile(script); !strings.Contains(string(data), "echo doctor") {
		t.Errorf("the script is not restored: %q", data)
	}

	// The help lists the commands of the binary on a machine that has nothing yet.
	got = invoke(map[string]string{"XDG_STATE_HOME": t.TempDir()}, nil, "--help")
	if got.code != exit.OK || !strings.Contains(got.stdout, "check the machine") {
		t.Errorf("help: code %d stdout %q", got.code, got.stdout)
	}
	// Without a home there is no place for the modules: a command is refused, the usage still prints.
	got = invoke(map[string]string{"HOME": ""}, nil, "doctor")
	if got.code != exit.Refused || !strings.Contains(got.stderr, "HOME is not set") {
		t.Errorf("no home: code %d stderr %q", got.code, got.stderr)
	}
}

// A checkout is not checked against the binary, so every run of a command says that it is in use.
func TestCheckoutNotice(t *testing.T) {
	dir := fakeRoot(t)
	got := invoke(map[string]string{"RIGZ_ROOT": dir}, nil, "doctor")
	if !strings.Contains(got.stderr, "running the modules of the checkout "+dir) {
		t.Errorf("stderr %q", got.stderr)
	}
	// The output of shell init is evaluated by every new shell, so it stays silent.
	got = invoke(map[string]string{"RIGZ_ROOT": dir}, nil, "shell", "init", "zsh")
	if got.stderr != "" {
		t.Errorf("shell init prints to the terminal: %q", got.stderr)
	}
}

// rigz help starts justz in a folder with the generated files; without justz
// it answers with what it knows itself.
func TestHelpThroughJustz(t *testing.T) {
	dir := fakeRoot(t)
	state := t.TempDir()
	vars := map[string]string{"RIGZ_ROOT": dir, "XDG_STATE_HOME": state, "RIGZ_PLATFORM_OS": "linux"}

	programs = map[string]string{"justz": "/fake/justz"}
	got := invoke(vars, nil, "help", "tool", "git", "--json")
	programs = map[string]string{}
	want := []string{"/fake/justz", "help", "tool", "git", "--json"}
	if got.path != "/fake/justz" || strings.Join(got.argv, " ") != strings.Join(want, " ") {
		t.Fatalf("argv %v, want %v (stderr %q)", got.argv, want, got.stderr)
	}
	if filepath.Dir(got.dir) != filepath.Join(state, "rigz", "gen") {
		t.Errorf("justz starts in %q, not in a folder of generated files", got.dir)
	}
	recipes, err := os.ReadFile(filepath.Join(got.dir, "just", "tool.just"))
	if err != nil || !strings.Contains(string(recipes), "wsl *args") || !strings.Contains(string(recipes), `[doc("code on wsl")]`) {
		t.Errorf("the recipes of the tool group on linux: %v\n%s", err, recipes)
	}

	programs = map[string]string{"justz": "/fake/justz"}
	vars["RIGZ_PLATFORM_OS"] = "macos"
	got = invoke(vars, nil, "help", "tool", "wsl")
	programs = map[string]string{}
	vars["RIGZ_PLATFORM_OS"] = "linux"
	if got.code != exit.Usage || got.argv != nil || !strings.Contains(got.stderr, "tool wsl runs on linux only") {
		t.Errorf("help of a command of the other system: code %d argv %v stderr %q", got.code, got.argv, got.stderr)
	}

	got = invoke(vars, nil, "help")
	if got.code != exit.OK || got.argv != nil || !strings.Contains(got.stdout, "check the machine") || !strings.Contains(got.stdout, "brew install igorlino/tap/justz") {
		t.Errorf("no justz, no words: code %d stdout %q stderr %q", got.code, got.stdout, got.stderr)
	}
	got = invoke(vars, nil, "help", "tool", "git")
	if len(got.argv) != 3 || got.argv[2] != "-h" || !strings.HasSuffix(got.argv[1], filepath.Join("tool-git", "git.sh")) {
		t.Errorf("no justz, one command: argv %v", got.argv)
	}
	got = invoke(vars, nil, "help", "tool")
	if got.code != exit.OK || !strings.Contains(got.stdout, "git helper") {
		t.Errorf("no justz, one group: code %d stdout %q", got.code, got.stdout)
	}
}
