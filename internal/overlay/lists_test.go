package overlay

import (
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/igorlino/rigz/internal/datalist"
)

// The summary names every list of rigz that the overlay changes, and a list
// that the approved content did not change needs a new approval.
func TestDescribeNamesTheLists(t *testing.T) {
	datalist.Register("tool-demo", []datalist.Spec{{File: "picks.<system>.json", Key: "key"}})
	dir := t.TempDir()
	mod := filepath.Join(dir, "modules", "mine")
	if err := os.MkdirAll(filepath.Join(mod, "data"), 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(name, body string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(mod, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("module.json", `{"id": "mine", "uses": ["tool-demo"]}`)
	write("data/picks.macos.json", `{"entries": []}`)
	write("data/other.json", `{}`)
	sum, err := Describe(dir)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"picks.macos.json of tool-demo (mine)"}; !slices.Equal(sum.Lists, want) {
		t.Errorf("lists: %q, want %q", sum.Lists, want)
	}
	if fresh := sum.New(Summary{}); len(fresh) != 1 || fresh[0] != "Lists of what rigz installs: picks.macos.json of tool-demo (mine)" {
		t.Errorf("new: %q", fresh)
	}
	if fresh := sum.New(sum); len(fresh) != 0 {
		t.Errorf("the same content is new: %q", fresh)
	}
}
