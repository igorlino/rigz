package registry

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const sample = `{"id": "sample", "groups": {
  "core": {"commands": {"setup": {"desc": "set up"}}},
  "tool": {"title": "Tools", "commands": {
    "git": {"desc": "git"},
    "wsl": {"desc": "wsl", "os": ["linux"]},
    "vscode": {"systems": {"linux": {"desc": "code on wsl"}, "macos": {"desc": "code on mac"}}}
  }}
}}`

func load(t *testing.T) *Registry {
	t.Helper()
	root := t.TempDir()
	writeModule(t, root, "sample", sample)
	r, err := Load(root)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func TestOn(t *testing.T) {
	r := load(t)
	tool := r.Groups["tool"].Commands
	if e, ok := tool["git"].On("macos"); !ok || e.Desc != "git" {
		t.Errorf("git on macos: %v %v", e, ok)
	}
	if _, ok := tool["wsl"].On("macos"); ok {
		t.Error("wsl exists on macos")
	}
	if _, ok := tool["wsl"].On("linux"); !ok {
		t.Error("wsl does not exist on linux")
	}
	if e, _ := tool["vscode"].On("linux"); e.Desc != "code on wsl" {
		t.Errorf("vscode on linux: %q", e.Desc)
	}
	if e, _ := tool["vscode"].On("macos"); e.Desc != "code on mac" {
		t.Errorf("vscode on macos: %q", e.Desc)
	}
}

func TestNames(t *testing.T) {
	r := load(t)
	if got := r.GroupNames(); len(got) != 1 || got[0] != "tool" {
		t.Errorf("groups: %v, want only tool", got)
	}
	got := r.Groups["tool"].CommandNames()
	if len(got) != 3 || got[0] != "git" || got[2] != "wsl" {
		t.Errorf("commands: %v", got)
	}
}

func TestLoadErrors(t *testing.T) {
	if _, err := Load(t.TempDir()); err == nil {
		t.Error("a root without a registry gives no error")
	}
}

func TestScript(t *testing.T) {
	if p := Script("git", Command{Module: "tool-git", Dir: filepath.Join("modules", "tool-git")}); p != filepath.Join("modules", "tool-git", "git.sh") {
		t.Errorf("tool git: %q", p)
	}
}

// writeModule writes the manifest of one module below the root.
func writeModule(t *testing.T, root, folder, content string) {
	t.Helper()
	dir := filepath.Join(root, ModulesDir, folder)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, ManifestName), []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestModules(t *testing.T) {
	root := t.TempDir()
	writeModule(t, root, "core", `{"id": "core", "groups": {
	  "core": {"commands": {"setup": {"desc": "set up"}}},
	  "tool": {"title": "Tools", "desc": "the tools"}}}`)
	writeModule(t, root, "tool-git", `{"id": "tool-git", "groups": {"tool": {"commands": {"git": {"desc": "git"}}}}}`)
	writeModule(t, root, "tool-wsl", `{"id": "tool-wsl", "groups": {"tool": {"commands": {"wsl": {"desc": "wsl", "os": ["linux"]}}}}}`)
	r, err := Load(root)
	if err != nil {
		t.Fatal(err)
	}
	tool := r.Groups["tool"]
	if tool.Title != "Tools" || tool.Desc != "the tools" {
		t.Errorf("the group takes its title from the module that gives one: %q %q", tool.Title, tool.Desc)
	}
	if got := tool.CommandNames(); len(got) != 2 || got[0] != "git" || got[1] != "wsl" {
		t.Errorf("commands of two modules in one group: %v", got)
	}
	if got := tool.Commands["git"].Module; got != "tool-git" {
		t.Errorf("module of git: %q", got)
	}
	if got := r.Groups["core"].Commands["setup"].Module; got != "core" {
		t.Errorf("module of setup: %q", got)
	}
}

func TestModuleFaults(t *testing.T) {
	cases := []struct{ name, folder, content, want string }{
		{"an id that is not the folder", "tool-git", `{"id": "git", "groups": {}}`, "must be the name of the folder"},
		{"an id with a wrong form", "Tool_Git", `{"id": "Tool_Git", "groups": {}}`, "must match"},
		{"a manifest that is not JSON", "tool-git", `{`, "module.json"},
		{"a group with a line end", "tool-other", `{"id": "tool-other", "groups": {"x\ny": {"commands": {}}}}`, "the group \"x\\ny\" must match"},
		{"a command with a space", "tool-other", `{"id": "tool-other", "groups": {"tool": {"commands": {"a b": {"desc": "d"}}}}}`, "the command \"a b\" of the group tool must match"},
		{"a command with an escape", "tool-other", `{"id": "tool-other", "groups": {"tool": {"commands": {"a\u001b[2J": {"desc": "d"}}}}}`, "must match"},
		{"a command of another module", "tool-other", `{"id": "tool-other", "groups": {"tool": {"commands": {"git": {"desc": "again"}}}}}`, "is in two modules: tool-base and tool-other"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			root := t.TempDir()
			writeModule(t, root, "tool-base", `{"id": "tool-base", "groups": {"tool": {"commands": {"git": {"desc": "git"}}}}}`)
			writeModule(t, root, c.folder, c.content)
			_, err := Load(root)
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Errorf("error %v, want it to contain %q", err, c.want)
			}
		})
	}
}

// The registry of this repository loads, and every command has its script,
// except a command that the binary runs itself.
func TestRepositoryRegistry(t *testing.T) {
	root := filepath.Join("..", "..")
	r, err := Load(root)
	if err != nil {
		t.Fatal(err)
	}
	for groupName, group := range r.Groups {
		for name := range group.Commands {
			cmd := group.Commands[name]
			_, err := os.Stat(Script(name, cmd))
			switch {
			case cmd.Builtin && err == nil:
				// The binary runs a builtin command itself; a script would never run.
				t.Errorf("%s %s is builtin and has a script", groupName, name)
			case !cmd.Builtin && err != nil:
				t.Errorf("%s %s: %v", groupName, name, err)
			}
			// A reserved letter or name means the same in every command.
			entries := []Entry{cmd.Entry}
			for _, entry := range cmd.Systems {
				entries = append(entries, entry)
			}
			for _, entry := range entries {
				for _, arg := range entry.Args {
					if problem := ReservedFlagProblem(arg.Name); problem != "" {
						t.Errorf("%s %s, arg %q: %s", groupName, name, arg.Name, problem)
					}
				}
			}
		}
	}
}

func TestReservedFlagProblem(t *testing.T) {
	for name, wrong := range map[string]bool{
		"-n, --dry-run":      false,
		"-h, --help":         false,
		"-c, --check":        false,
		"-C, --category <c>": false,
		"--force":            false,
		"--dry-run":          false,
		"[path...]":          false,
		"-k, --key <app>":    false,
		"-n, --name <app>":   true,
		"-d, --dry-run":      true,
		"-y, --yolo":         true,
		"-v, --version <v>":  true,
		"-q, --quit":         true,
		"-n":                 true,
	} {
		if got := ReservedFlagProblem(name) != ""; got != wrong {
			t.Errorf("%q: problem %v, want %v (%s)", name, got, wrong, ReservedFlagProblem(name))
		}
	}
}
