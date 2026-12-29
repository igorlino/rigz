package fetch

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The downloads of every module of this repository are valid, and a pin that a
// bootstrap script repeats, because it runs before rigz is there, is the same.
func TestRepositoryDownloads(t *testing.T) {
	root := filepath.Join("..", "..")
	files, err := filepath.Glob(filepath.Join(root, "modules", "*", "data", FileName))
	if err != nil || len(files) == 0 {
		t.Fatalf("no %s found: %v", FileName, err)
	}
	sets := map[string]Set{}
	for _, file := range files {
		s, err := Load(file)
		if err != nil {
			t.Errorf("%v", err)
			continue
		}
		if len(s.Downloads) == 0 {
			t.Errorf("%s: no download", file)
		}
		for _, p := range s.Problems() {
			t.Errorf("%s: %s", file, p)
		}
		sets[filepath.Base(filepath.Dir(filepath.Dir(file)))] = s
	}

	repeats := []struct {
		script, module string
		ids            []string
	}{
		{"bootstrap/bootstrap.sh", "tool-wsl", []string{"homebrew-install"}},
		{"bootstrap/bootstrap.ps1", "tool-omz", []string{"meslo-regular", "meslo-bold", "meslo-italic", "meslo-bold-italic"}},
	}
	for _, r := range repeats {
		data, err := os.ReadFile(filepath.Join(root, r.script))
		if err != nil {
			t.Fatal(err)
		}
		for _, id := range r.ids {
			d, ok := sets[r.module].Downloads[id]
			if !ok {
				t.Errorf("the module %s pins no download %s", r.module, id)
				continue
			}
			if !strings.Contains(string(data), d.Version) || !strings.Contains(string(data), d.Files[Any].SHA256) {
				t.Errorf("%s does not hold the version and the sha256 of %s of the module %s", r.script, id, r.module)
			}
		}
	}
}
