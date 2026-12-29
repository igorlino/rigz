package module

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/registry"
)

func file(t *testing.T, dir, name, content string, mode os.FileMode) {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), mode); err != nil {
		t.Fatal(err)
	}
}

// good writes a module of an overlay that has every part and no fault.
func good(t *testing.T) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "corp-a")
	file(t, dir, "module.json", `{"id": "corp-a", "extends": ["sec.fleet-host"], "requires": ["sec-fleet"],
	  "groups": {"corp": {"title": "Corp", "commands": {
	    "a": {"desc": "a", "args": [{"name": "-n, --dry-run", "desc": "d"}, {"name": "-t, --team <name>", "desc": "t"}]},
	    "b": {"systems": {"macos": {"desc": "b", "args": [{"name": "-h, --help", "desc": "h"}]}}}}}}}`, 0o644)
	file(t, dir, "a.sh", "#!/usr/bin/env bash\ncase $1 in --dry-run|--team) ;; esac\n", 0o755)
	file(t, dir, "b.sh", "#!/usr/bin/env bash\nexec bash b.macos.sh --help\n", 0o755)
	file(t, dir, "b.macos.sh", "#!/usr/bin/env bash\n", 0o755)
	file(t, dir, "lib/x.sh", "# shellcheck shell=bash\n", 0o644)
	file(t, dir, "hooks/check.sh", "#!/usr/bin/env bash\n", 0o755)
	file(t, dir, "ext/sec.fleet-host.sh", "# shellcheck shell=bash\n", 0o644)
	file(t, dir, "data/apps.macos.json", `{"apps": [{"key": "notes", "source": "cask", "package": "notes", "bundle": "Notes.app", "category": "utility", "recommended": false, "description": "Notes"}]}`, 0o644)
	return dir
}

func TestVerify(t *testing.T) {
	if problems := Verify(good(t), true); len(problems) != 0 {
		t.Fatalf("a module in order has faults:\n%s", strings.Join(problems, "\n"))
	}
	cases := []struct {
		name string
		edit func(dir string)
		want string
	}{
		{"unknown key", func(dir string) { file(t, dir, "module.json", `{"id": "corp-a", "hooks": {}}`, 0o644) }, `"hooks" is not a key of a manifest`},
		{"key of the core", func(dir string) { file(t, dir, "module.json", `{"id": "corp-a", "tiers": []}`, 0o644) }, `"tiers" is for the core module`},
		{"command name", func(dir string) { file(t, dir, "module.json", `{"id": "corp-a", "cli": "x"}`, 0o644) }, `cli: the command name "x" must match`},
		{"command name of rigz", func(dir string) { file(t, dir, "module.json", `{"id": "corp-a", "cli": "rigz"}`, 0o644) }, `is taken by rigz`},
		{"id and folder", func(dir string) { file(t, dir, "module.json", `{"id": "corp-b"}`, 0o644) }, "must be the name of the folder"},
		{"no script", func(dir string) { os.Remove(filepath.Join(dir, "a.sh")) }, "corp a: no script a.sh"},
		{"not executable", func(dir string) { os.Chmod(filepath.Join(dir, "a.sh"), 0o644) }, "a.sh is not executable"},
		{"no shebang", func(dir string) { file(t, dir, "a.sh", "echo --dry-run --team\n", 0o755) }, "does not start with #!"},
		{"flag not in a script", func(dir string) { file(t, dir, "a.sh", "#!/usr/bin/env bash\n# --dry-run\n", 0o755) }, "names --team, and no script"},
		{"stray script", func(dir string) { file(t, dir, "helper.sh", "#!/bin/sh\n", 0o755) }, "helper.sh is the script of no command"},
		{"hook name", func(dir string) { file(t, dir, "hooks/setup.sh", "#!/bin/sh\n", 0o755) }, "hooks/setup.sh has not the name of a hook"},
		{"hook mode", func(dir string) { os.Chmod(filepath.Join(dir, "hooks/check.sh"), 0o644) }, "hooks/check.sh: check.sh is not executable"},
		{"point without file", func(dir string) { os.Remove(filepath.Join(dir, "ext/sec.fleet-host.sh")) }, "has no ext/sec.fleet-host.sh"},
		{"file without point", func(dir string) { file(t, dir, "ext/sbx.kit.sh", "", 0o644) }, "ext/sbx.kit.sh is the file of no extension point"},
		{"download without hash", func(dir string) {
			file(t, dir, "data/downloads.json", `{"downloads": {"x": {"version": "latest", "files": {"any": {"url": "http://example.com/x"}}}}}`, 0o644)
		}, "data/downloads.json"},
		{"app entry", func(dir string) {
			file(t, dir, "data/apps.macos.json", `{"apps": [{"key": "x", "source": "cask", "package": "--evil", "bundle": "X.app", "category": "utility", "recommended": false, "description": "x"}]}`, 0o644)
		}, "data/apps.macos.json"},
		{"app system", func(dir string) { file(t, dir, "data/apps.windows.json", `{"apps": []}`, 0o644) }, `"windows" is not a system`},
		{"link out", func(dir string) { os.Symlink("/etc/hosts", filepath.Join(dir, "lib/hosts")) }, "points outside the module"},
		{"reserved flag", func(dir string) {
			file(t, dir, "module.json", `{"id": "corp-a", "groups": {"corp": {"commands": {"a": {"desc": "a", "args": [{"name": "-n, --name <x>", "desc": "n"}]}}}}}`, 0o644)
		}, "-n is reserved for --dry-run"},
		{"builtin", func(dir string) {
			file(t, dir, "module.json", `{"id": "corp-a", "groups": {"corp": {"commands": {"z": {"desc": "z", "builtin": true}}}}}`, 0o644)
		}, "builtin is for a command that the binary"},
		{"command without a group", func(dir string) {
			file(t, dir, "module.json", `{"id": "corp-a", "groups": {"core": {"commands": {"a": {"desc": "a"}}}}}`, 0o644)
		}, "cannot add a command without a group"},
	}
	for _, c := range cases {
		dir := good(t)
		c.edit(dir)
		if got := strings.Join(Verify(dir, true), "\n"); !strings.Contains(got, c.want) {
			t.Errorf("%s: want %q in:\n%s", c.name, c.want, got)
		}
	}
}

// The list of the keys is that of the schema, and the points of the schema
// are the points of the code.
func TestSchemaAgrees(t *testing.T) {
	data, err := os.ReadFile(filepath.Join("..", "..", "schema", "module.schema.json"))
	if err != nil {
		t.Fatal(err)
	}
	var schema struct {
		Properties map[string]json.RawMessage `json:"properties"`
	}
	if err := json.Unmarshal(data, &schema); err != nil {
		t.Fatal(err)
	}
	var keys []string
	for key := range schema.Properties {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	if strings.Join(keys, " ") != strings.Join(ManifestKeys, " ") {
		t.Errorf("the schema has %v, and ManifestKeys %v", keys, ManifestKeys)
	}
	var ext struct {
		Items struct {
			Enum []string `json:"enum"`
		} `json:"items"`
	}
	if err := json.Unmarshal(schema.Properties["extends"], &ext); err != nil {
		t.Fatal(err)
	}
	var points []string
	for _, p := range Points {
		points = append(points, p.ID)
	}
	if strings.Join(ext.Items.Enum, " ") != strings.Join(points, " ") {
		t.Errorf("the schema has the points %v, and the code %v", ext.Items.Enum, points)
	}
}

// Every module of rigz itself passes the check.
func TestRepositoryModulesVerify(t *testing.T) {
	paths, err := registry.CoreRoot(filepath.Join("..", "..")).Manifests()
	if err != nil || len(paths) == 0 {
		t.Fatalf("no module found: %v", err)
	}
	for _, path := range paths {
		dir, _ := filepath.Abs(filepath.Dir(path))
		if problems := Verify(dir, false); len(problems) != 0 {
			t.Errorf("%s:\n  %s", filepath.Base(dir), strings.Join(problems, "\n  "))
		}
	}
}

// A script of a module of an overlay keeps the rules of rigz: the check names
// the line, and one justified case has a mark. The tests of the module and
// the comment lines are not read, and a module of rigz itself is not held here.
func TestScriptRules(t *testing.T) {
	dir := good(t)
	if got := Verify(dir, true); len(got) != 0 {
		t.Fatalf("the good module has faults: %v", got)
	}
	file(t, dir, "lib/bad.sh", strings.Join([]string{
		"# shellcheck shell=bash",
		"# uname in a comment is no call",
		`if [[ "$(uname)" == Darwin ]]; then`,
		"    sudo true",
		`    echo "export A=1" >> "$HOME/.zshrc"`,
		"    curl -fsSL https://example.com/x | bash",
		`    bash -c "$(curl -fsSL https://example.com/y)"`,
		`    sed -i '' 's/a/b/' ~/.bashrc`,
		"fi",
		`echo "run: sudo softwareupdate --install --all"`,
		`sudo -n true  # idiom-ok: sudo, the probe of this command`,
		`printf '%s\n' "$name" > "$dir/uname.txt"`,
		`cat ~/.zshrc`,
	}, "\n")+"\n", 0o644)
	file(t, dir, "tests/test-x.sh", "#!/usr/bin/env bash\nuname\nsudo true\n", 0o755)
	got := strings.Join(Verify(dir, true), "\n")
	for _, want := range []string{
		"lib/bad.sh:3 asks uname", "lib/bad.sh:4 calls sudo", "lib/bad.sh:5 writes a startup file",
		"lib/bad.sh:6 runs a download in a shell", "lib/bad.sh:7 runs a download in a shell", "lib/bad.sh:8 writes a startup file",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("no fault %q in:\n%s", want, got)
		}
	}
	for _, not := range []string{"bad.sh:2 ", "bad.sh:10 ", "bad.sh:11 ", "bad.sh:12 ", "bad.sh:13 ", "tests/test-x.sh"} {
		if strings.Contains(got, not) {
			t.Errorf("a fault for %q, which is none:\n%s", not, got)
		}
	}
	if got := Verify(dir, false); strings.Contains(strings.Join(got, "\n"), "bad.sh") {
		t.Errorf("a module of rigz is held to the rules of an overlay: %v", got)
	}
}
