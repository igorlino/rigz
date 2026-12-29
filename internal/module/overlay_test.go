package module

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/registry"
)

// roots builds the core and one overlay, and returns what both loaders say.
func roots(t *testing.T, core, over map[string]string, skipped []string) ([]Module, *registry.Registry) {
	t.Helper()
	rs := []registry.Root{registry.CoreRoot(tree(t, core)), {Source: "corp", Dir: filepath.Join(tree(t, over), "modules")}}
	// Every module that extends a point has the file of the point.
	for _, r := range rs {
		paths, _ := r.Manifests()
		for _, path := range paths {
			data, _ := os.ReadFile(path)
			for _, p := range Points {
				if strings.Contains(string(data), `"`+p.ID+`"`) && !strings.Contains(filepath.Dir(path), "nofile") {
					ext := filepath.Join(filepath.Dir(path), ExtDir)
					os.MkdirAll(ext, 0o755)
					os.WriteFile(filepath.Join(ext, p.ID+".sh"), nil, 0o644)
				}
			}
		}
	}
	reg, faults, err := registry.LoadAll(rs, skipped)
	if err != nil {
		t.Fatal(err)
	}
	modules, err := Load(rs, "macos", skipped, faults)
	if err != nil {
		t.Fatal(err)
	}
	return modules, reg
}

func state(t *testing.T, modules []Module, id, source string) Module {
	t.Helper()
	for _, m := range modules {
		if m.ID == id && m.Source == source {
			return m
		}
	}
	t.Fatalf("no module %s of %s in %s", id, source, ids(modules))
	return Module{}
}

var coreTree = map[string]string{
	"core":      `{"id": "core"}`,
	"tool-go":   `{"id": "tool-go", "groups": {"tool": {"commands": {"go": {"desc": "go"}}}}}`,
	"sec-fleet": `{"id": "sec-fleet", "groups": {"sec": {"commands": {"fleet": {"desc": "fleet"}}}}}`,
	"needs-go":  `{"id": "needs-go", "requires": ["tool-go"]}`,
}

// A fault in a module of an overlay disables that module with the reason, and
// every other module keeps working. An overlay never takes the place of a
// module of rigz: of two that want the same thing, the later one loses.
func TestOverlayFaults(t *testing.T) {
	modules, reg := roots(t, coreTree, map[string]string{
		"corp-ok":     `{"id": "corp-ok", "requires": ["tool-go"], "extends": ["sec.fleet-host"], "groups": {"corp": {"commands": {"ok": {"desc": "ok"}}}}}`,
		"tool-go":     `{"id": "tool-go", "groups": {"tool": {"commands": {"other": {"desc": "o"}}}}}`,
		"corp-cmd":    `{"id": "corp-cmd", "groups": {"tool": {"commands": {"go": {"desc": "mine"}}}}}`,
		"corp-core":   `{"id": "corp-core", "groups": {"core": {"commands": {"setup": {"desc": "mine"}}}}}`,
		"corp-second": `{"id": "corp-second", "extends": ["sec.fleet-host"]}`,
		"corp-point":  `{"id": "corp-point", "extends": ["no.such-point"]}`,
		"corp-nofile": `{"id": "corp-nofile", "extends": ["sbx.kit"]}`,
		"corp-json":   `{"id": `,
		"corp-loop-a": `{"id": "corp-loop-a", "requires": ["corp-loop-b"]}`,
		"corp-loop-b": `{"id": "corp-loop-b", "requires": ["corp-loop-a"]}`,
		"corp-needs":  `{"id": "corp-needs", "requires": ["corp-second"]}`,
		"wrong-name":  `{"id": "corp-other"}`,
	}, nil)
	if m := state(t, modules, "corp-ok", "corp"); !m.Enabled {
		t.Errorf("corp-ok is disabled: %s", m.Reason)
	}
	for id, reason := range map[string]string{
		"tool-go":     "already the module in",
		"corp-cmd":    `the command "go" of the group "tool" is in two modules: tool-go and corp-cmd`,
		"corp-core":   "cannot add a command without a group",
		"corp-second": "extends sec.fleet-host, which takes one owner and has corp-ok",
		"corp-point":  "not an extension point",
		"corp-nofile": "has no ext/sbx.kit.sh",
		"corp-json":   "unexpected end of JSON input",
		"corp-loop-a": "in a loop",
		"corp-loop-b": "in a loop",
		"corp-needs":  "requires corp-second, which is disabled",
		"corp-other":  "must be the name of the folder",
	} {
		m := state(t, modules, id, "corp")
		if m.Enabled || !strings.Contains(m.Reason, reason) {
			t.Errorf("%s: enabled=%t, reason %q, want %q", id, m.Enabled, m.Reason, reason)
		}
	}
	// The modules of rigz are as they were, and the commands are theirs.
	for _, id := range []string{"core", "tool-go", "sec-fleet", "needs-go"} {
		if m := state(t, modules, id, registry.CoreSource); !m.Enabled {
			t.Errorf("%s of rigz is disabled: %s", id, m.Reason)
		}
	}
	if cmd := reg.Groups["tool"].Commands["go"]; cmd.Module != "tool-go" || !strings.Contains(cmd.Dir, "tool-go") {
		t.Errorf("tool go is of %s in %s", cmd.Module, cmd.Dir)
	}
	if _, ok := reg.Groups["tool"].Commands["other"]; ok {
		t.Error("a command of a module that was left out is in the registry")
	}
	if cmd := reg.Groups["corp"].Commands["ok"]; cmd.Module != "corp-ok" {
		t.Error("the command of the overlay is not in the registry")
	}
	if owners := Owners(modules, "sec.fleet-host"); len(owners) != 1 || owners[0].ID != "corp-ok" {
		t.Errorf("owners of sec.fleet-host: %s", ids(owners))
	}
}

// An overlay module stands in for a module of rigz only when the local file
// leaves that module out. It then has its command names, and a module that
// requires the module of rigz keeps working.
func TestProvides(t *testing.T) {
	over := map[string]string{
		"corp-go": `{"id": "corp-go", "provides": ["tool-go"], "groups": {"tool": {"commands": {"go": {"desc": "corporate go"}}}}}`,
	}
	modules, reg := roots(t, coreTree, over, nil)
	if m := state(t, modules, "corp-go", "corp"); m.Enabled || !strings.Contains(m.Reason, "in two modules") {
		t.Errorf("corp-go beside an enabled tool-go: enabled=%t %q", m.Enabled, m.Reason)
	}
	if reg.Groups["tool"].Commands["go"].Module != "tool-go" {
		t.Error("the overlay took a command of an enabled module")
	}

	modules, reg = roots(t, coreTree, over, []string{"tool-go"})
	if m := state(t, modules, "corp-go", "corp"); !m.Enabled {
		t.Errorf("corp-go for a module that is left out: %s", m.Reason)
	}
	if reg.Groups["tool"].Commands["go"].Module != "corp-go" {
		t.Error("the command is not that of the module that stands in")
	}
	if m := state(t, modules, "needs-go", registry.CoreSource); !m.Enabled {
		t.Errorf("a module that requires tool-go is disabled: %s", m.Reason)
	}

	// Without "provides" a module that is left out keeps its command names.
	modules, _ = roots(t, coreTree, map[string]string{
		"corp-go": `{"id": "corp-go", "groups": {"tool": {"commands": {"go": {"desc": "corporate go"}}}}}`,
	}, []string{"tool-go"})
	if m := state(t, modules, "corp-go", "corp"); m.Enabled {
		t.Error("an overlay took the commands of a module without naming it in provides")
	}
	// And a module of rigz cannot use "provides".
	core := map[string]string{"core": `{"id": "core"}`, "a": `{"id": "a"}`, "b": `{"id": "b", "provides": ["a"]}`}
	modules, _ = roots(t, core, map[string]string{"corp-x": `{"id": "corp-x"}`}, []string{"a"})
	if m := state(t, modules, "b", registry.CoreSource); m.Enabled {
		t.Error("a module of rigz used provides")
	}
}
