package overlay

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func module(t *testing.T, dir, id, manifest string) {
	t.Helper()
	mod := filepath.Join(dir, "modules", id)
	if err := os.MkdirAll(mod, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(mod, "module.json"), []byte(manifest), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestCommandNameNeedsApproval(t *testing.T) {
	dir := t.TempDir()
	module(t, dir, "acme-a", `{"id": "acme-a", "cli": "acme"}`)
	module(t, dir, "acme-b", `{"id": "acme-b"}`)
	sum, err := Describe(dir)
	if err != nil || sum.Command != "acme" {
		t.Fatalf("the summary has the command name: %q %v", sum.Command, err)
	}
	// An overlay that was approved without a name must be approved again.
	added := sum.New(Summary{Modules: sum.Modules})
	if len(added) != 1 || !strings.Contains(added[0], "A command name on the PATH: acme (and acmeh") {
		t.Fatalf("a new command name needs an approval: %v", added)
	}
	if again := sum.New(sum); len(again) != 0 {
		t.Fatalf("an approved name asks nothing: %v", again)
	}

	module(t, dir, "acme-b", `{"id": "acme-b", "cli": "other"}`)
	if _, err := Describe(dir); err == nil || !strings.Contains(err.Error(), "one command name") {
		t.Fatalf("two names in one overlay are refused: %v", err)
	}
	module(t, dir, "acme-b", `{"id": "acme-b", "cli": "justz"}`)
	if _, err := Describe(dir); err == nil || !strings.Contains(err.Error(), "is taken by rigz") {
		t.Fatalf("a name of rigz or its tools is refused: %v", err)
	}
}
