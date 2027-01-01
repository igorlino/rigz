package module

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/registry"
)

// tree writes one manifest per module, and the named hook files.
func tree(t *testing.T, manifests map[string]string, hooks ...string) string {
	t.Helper()
	root := t.TempDir()
	for id, body := range manifests {
		dir := filepath.Join(root, "modules", id)
		if err := os.MkdirAll(filepath.Join(dir, HooksDir), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "module.json"), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for _, hook := range hooks {
		if err := os.WriteFile(filepath.Join(root, "modules", hook), []byte("#!/usr/bin/env bash\n"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

func ids(modules []Module) string {
	var out []string
	for _, m := range modules {
		out = append(out, m.ID)
	}
	return strings.Join(out, " ")
}

// A module runs after the ones it requires, then by id.
func TestOrder(t *testing.T) {
	root := tree(t, map[string]string{
		"a":    `{"id": "a", "requires": ["z"]}`,
		"b":    `{"id": "b"}`,
		"core": `{"id": "core"}`,
		"z":    `{"id": "z", "requires": ["core"]}`,
	})
	modules, err := Load([]registry.Root{registry.CoreRoot(root)}, "macos", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got := ids(modules); got != "core z a b" {
		t.Errorf("order %q, want %q", got, "core z a b")
	}
}

// A module also runs after the ones it uses, where the order is free: uses is
// a wish, so a loop through it is no fault, and a disabled or unknown module in
// it changes nothing.
func TestOrderFollowsUses(t *testing.T) {
	root := tree(t, map[string]string{
		"a":    `{"id": "a", "uses": ["node", "gone"]}`,
		"core": `{"id": "core"}`,
		"node": `{"id": "node"}`,
		"x":    `{"id": "x", "uses": ["y"]}`,
		"y":    `{"id": "y", "uses": ["x"]}`,
	})
	modules, err := Load([]registry.Root{registry.CoreRoot(root)}, "macos", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got := ids(modules); got != "core node a y x" {
		t.Errorf("order %q, want %q", got, "core node a y x")
	}
	for _, m := range modules {
		if !m.Enabled {
			t.Errorf("%s is disabled: %s", m.ID, m.Reason)
		}
	}
}

func TestLoopIsAnError(t *testing.T) {
	root := tree(t, map[string]string{
		"a": `{"id": "a", "requires": ["b"]}`,
		"b": `{"id": "b", "requires": ["c"]}`,
		"c": `{"id": "c", "requires": ["a"]}`,
	})
	_, err := Load([]registry.Root{registry.CoreRoot(root)}, "macos", nil, nil)
	if err == nil || !strings.Contains(err.Error(), "a -> b -> c -> a") {
		t.Errorf("error %v, want one that names the loop a -> b -> c -> a", err)
	}
}

// A module is disabled for another system, by the local file, and when a
// module it requires is missing or disabled; the reason says which.
func TestDisabled(t *testing.T) {
	root := tree(t, map[string]string{
		"base":    `{"id": "base"}`,
		"child":   `{"id": "child", "requires": ["base"]}`,
		"grand":   `{"id": "grand", "requires": ["child"]}`,
		"linux":   `{"id": "linux", "os": ["linux"]}`,
		"orphan":  `{"id": "orphan", "requires": ["nothing"]}`,
		"user":    `{"id": "user", "uses": ["base"]}`,
		"withsys": `{"id": "withsys", "os": ["macos"]}`,
	})
	modules, err := Load([]registry.Root{registry.CoreRoot(root)}, "macos", []string{"base"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		"base":    "disabled in the local file",
		"child":   "requires base, which is disabled",
		"grand":   "requires child, which is disabled",
		"linux":   "runs on linux only",
		"orphan":  "requires nothing, which is not a module",
		"user":    "",
		"withsys": "",
	}
	for _, m := range modules {
		reason := want[m.ID]
		if m.Enabled != (reason == "") || !strings.Contains(m.Reason, reason) {
			t.Errorf("%s: enabled %v, reason %q; want reason %q", m.ID, m.Enabled, m.Reason, reason)
		}
		if m.OtherSystem != (m.ID == "linux") {
			t.Errorf("%s: other system %v", m.ID, m.OtherSystem)
		}
	}
	if got := Dependents(modules, "base"); len(got) != 0 {
		t.Errorf("dependents of a disabled tree: %v", got)
	}
	modules, _ = Load([]registry.Root{registry.CoreRoot(root)}, "macos", nil, nil)
	if got := strings.Join(Dependents(modules, "base"), " "); got != "child grand" {
		t.Errorf("dependents %q, want %q", got, "child grand")
	}
}

// The hooks are the files of the folder; the tag needs-sudo of one command
// lets the module ask for root; a check has a time limit by default.
func TestHooksSudoAndLimits(t *testing.T) {
	root := tree(t, map[string]string{
		"apps": `{"id": "apps", "timeout": {"check": 90, "update": 600}, "dryRun": ["update"],
			"groups": {"apps": {"commands": {"install": {"desc": "d", "tags": ["needs-sudo"]}}}}}`,
		"wsl":   `{"id": "wsl", "groups": {"tool": {"commands": {"wsl": {"systems": {"linux": {"desc": "d", "tags": ["needs-sudo"]}}}}}}}`,
		"plain": `{"id": "plain", "groups": {"tool": {"commands": {"p": {"desc": "d", "tags": ["read-only"]}}}}}`,
	}, "apps/hooks/update.sh", "apps/hooks/check.sh", "apps/hooks/notes.sh", "plain/hooks/install.sh")
	modules, err := Load([]registry.Root{registry.CoreRoot(root)}, "linux", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	apps, _ := Find(modules, "apps")
	wsl, _ := Find(modules, "wsl")
	plain, _ := Find(modules, "plain")
	if got := strings.Join(apps.Hooks, " "); got != "check update" {
		t.Errorf("hooks of apps %q, want %q", got, "check update")
	}
	if !apps.Sudo || !wsl.Sudo || plain.Sudo {
		t.Errorf("sudo: apps %v wsl %v plain %v", apps.Sudo, wsl.Sudo, plain.Sudo)
	}
	if apps.Limit(Check) != 90 || apps.Limit(Update) != 600 || plain.Limit(Check) != DefaultCheckSeconds || plain.Limit(Install) != 0 {
		t.Errorf("limits: %d %d %d %d", apps.Limit(Check), apps.Limit(Update), plain.Limit(Check), plain.Limit(Install))
	}
	if !plain.Has(Install) || plain.Has(Check) {
		t.Errorf("hooks of plain: %v", plain.Hooks)
	}
}

func TestUnknownHookNameIsAnError(t *testing.T) {
	for _, body := range []string{`{"id": "a", "timeout": {"chek": 3}}`, `{"id": "a", "dryRun": ["upgrade"]}`, `{"id": "a", "sudoHooks": ["upgrade"]}`} {
		root := tree(t, map[string]string{"a": body})
		if _, err := Load([]registry.Root{registry.CoreRoot(root)}, "macos", nil, nil); err == nil || !strings.Contains(err.Error(), "not a hook") {
			t.Errorf("%s: error %v", body, err)
		}
	}
}
