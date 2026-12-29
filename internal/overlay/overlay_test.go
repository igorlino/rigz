package overlay

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func write(t *testing.T, dir, name, content string, mode os.FileMode) {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), mode); err != nil {
		t.Fatal(err)
	}
}

// sample is an overlay with one module that has every part a summary names.
func sample(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	write(t, dir, "modules/corp-x/module.json", `{"id": "corp-x", "extends": ["sbx.kit"], "provides": ["tool-go"],
	  "groups": {"corp": {"commands": {"x": {"desc": "x", "tags": ["needs-sudo"]}, "y": {"desc": "y"}}}}}`, 0o644)
	write(t, dir, "modules/corp-x/x.sh", "echo x\n", 0o755)
	write(t, dir, "modules/corp-x/hooks/install.sh", "echo i\n", 0o755)
	write(t, dir, "modules/corp-x/hooks/notes.txt", "not a hook\n", 0o644)
	write(t, dir, "modules/corp-x/shell/init.zsh", "", 0o644)
	write(t, dir, "modules/corp-x/data/downloads.json", `{"downloads": {"tool": {"version": "1.2.3"}}}`, 0o644)
	write(t, dir, "modules/corp-x/data/apps.macos.json", `{"apps": [{"key": "notes", "source": "cask"}], "skip": ["peazip"]}`, 0o644)
	return dir
}

// The hash is of the content: the bytes, the path and the executable bit of
// every file, and not the history of git or a time.
func TestHash(t *testing.T) {
	dir := sample(t)
	first, err := Hash(dir)
	if err != nil {
		t.Fatal(err)
	}
	write(t, dir, ".git/HEAD", "ref\n", 0o644)
	write(t, dir, ".DS_Store", "x", 0o644)
	if again, _ := Hash(dir); again != first {
		t.Error("the history of git or a .DS_Store changed the hash")
	}
	write(t, dir, "modules/corp-x/x.sh", "echo X\n", 0o755)
	changed, _ := Hash(dir)
	if changed == first {
		t.Error("another content has the same hash")
	}
	if err := os.Chmod(filepath.Join(dir, "modules/corp-x/x.sh"), 0o644); err != nil {
		t.Fatal(err)
	}
	if mode, _ := Hash(dir); mode == changed {
		t.Error("the executable bit is not part of the hash")
	}
	write(t, dir, "modules/corp-x/new.sh", "", 0o644)
	if added, _ := Hash(dir); added == changed {
		t.Error("a new empty file is not part of the hash")
	}
}

// A run compares names, sizes and times; only a difference there reads the files.
func TestChanged(t *testing.T) {
	dir := sample(t)
	hash, _ := Hash(dir)
	quick, _ := Quick(dir)
	o := Entry{Name: "corp", Path: dir, Hash: hash, Quick: quick}
	for _, full := range []bool{false, true} {
		if changed, err := o.Changed(full); err != nil || changed {
			t.Errorf("full=%t: an untouched overlay counts as changed (%v)", full, err)
		}
	}
	// The same bytes with a new time: the quick hash differs, the content does not.
	write(t, dir, "modules/corp-x/x.sh", "echo x\n", 0o755)
	later := o
	later.Quick = "other"
	if changed, _ := later.Changed(false); changed {
		t.Error("a new time alone counts as a change")
	}
	write(t, dir, "modules/corp-x/x.sh", "echo y\n", 0o755)
	if changed, _ := later.Changed(false); !changed {
		t.Error("a changed file is not found")
	}
	// The same names, sizes and times hide a change from the quick look, and
	// the full look finds it.
	o.Quick, _ = Quick(dir)
	if changed, _ := o.Changed(false); changed {
		t.Error("the quick look read the files")
	}
	if changed, _ := o.Changed(true); !changed {
		t.Error("the full look did not find the change")
	}
	if changed, _ := (Entry{Path: dir, Dev: true}).Changed(true); changed {
		t.Error("the folder of an author has no approved content")
	}
}

func TestDescribe(t *testing.T) {
	sum, err := Describe(sample(t))
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]string{}
	for _, p := range sum.Parts() {
		got[p.Title] = strings.Join(p.Lines, "|")
	}
	want := map[string]string{
		"Modules":             "corp-x",
		"Commands":            "corp x|corp y",
		"Apps of the catalog": "notes (macos, cask)|peazip (macos, left out)",
		"Hooks (run by rigz setup, doctor and update)": "corp-x:install",
		"Code for every new shell":                     "corp-x",
		"Extension points":                             "sbx.kit (corp-x)",
		"Stands in for":                                "tool-go (corp-x)",
		"May run commands as root":                     "corp-x",
		"Downloads":                                    "corp-x: tool 1.2.3",
	}
	for title, lines := range want {
		if got[title] != lines {
			t.Errorf("%s: %q, want %q", title, got[title], lines)
		}
	}
	if _, err := Describe(t.TempDir()); err == nil {
		t.Error("a folder without a module is an overlay")
	}
}

// A new approval is for what lets the overlay run code or change the machine,
// not for a new command or a new app.
func TestNew(t *testing.T) {
	old := Summary{Commands: []string{"corp x"}, Hooks: []string{"corp-x:install"}}
	now := Summary{
		Commands: []string{"corp x", "corp z"}, Apps: []string{"notes (macos, cask)"},
		Hooks: []string{"corp-x:install", "corp-x:update"}, Sudo: []string{"corp-x"}, Downloads: []string{"corp-x: tool 2"},
	}
	got := strings.Join(now.New(old), "|")
	for _, want := range []string{"corp-x:update", "May run commands as root: corp-x", "Downloads: corp-x: tool 2"} {
		if !strings.Contains(got, want) {
			t.Errorf("New lacks %q: %s", want, got)
		}
	}
	if strings.Contains(got, "corp z") || strings.Contains(got, "notes") || strings.Contains(got, "corp-x:install") {
		t.Errorf("New names what needs no approval: %s", got)
	}
}

// The copy is all of what was approved: no history, and no link out of it.
func TestCopy(t *testing.T) {
	dir := sample(t)
	write(t, dir, ".git/config", "x", 0o644)
	if err := os.Symlink("x.sh", filepath.Join(dir, "modules/corp-x/link.sh")); err != nil {
		t.Fatal(err)
	}
	to := filepath.Join(t.TempDir(), "copy")
	if err := Copy(dir, to); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(to, ".git")); err == nil {
		t.Error("the history of git was copied")
	}
	a, _ := Hash(dir)
	b, _ := Hash(to)
	if a != b {
		t.Error("the copy has another hash than its origin")
	}
	if info, err := os.Stat(filepath.Join(to, "modules/corp-x/x.sh")); err != nil || info.Mode()&0o111 == 0 {
		t.Error("the copy lost the executable bit")
	}
	for _, target := range []string{"/etc/hosts", "../../../outside"} {
		link := filepath.Join(dir, "modules/corp-x/out")
		os.Remove(link)
		if err := os.Symlink(target, link); err != nil {
			t.Fatal(err)
		}
		if err := Copy(dir, filepath.Join(t.TempDir(), "c")); err == nil || !strings.Contains(err.Error(), "outside the overlay") {
			t.Errorf("a link to %s was copied: %v", target, err)
		}
	}
}

func TestLoadAndSave(t *testing.T) {
	cfg := filepath.Join(t.TempDir(), "rigz")
	if f, err := Load(cfg); err != nil || len(f.Overlays) != 0 {
		t.Fatalf("a machine without the file: %v %v", f, err)
	}
	f := File{Overlays: []Entry{{Name: "corp", Path: "/x/corp", Origin: "/src"}}}
	if err := Save(cfg, f); err != nil {
		t.Fatal(err)
	}
	back, err := Load(cfg)
	if err != nil || len(back.Overlays) != 1 || back.Overlays[0].Root().Dir != "/x/corp/modules" {
		t.Fatalf("read back: %+v %v", back, err)
	}
	if _, i := back.Find("corp"); i != 0 {
		t.Error("Find does not find the overlay")
	}
	for _, bad := range []string{
		`{"schema": 9, "overlays": []}`,
		`{"schema": 1, "overlays": [{"name": "core", "path": "/x"}]}`,
		`{"schema": 1, "overlays": [{"name": "a", "path": "relative"}]}`,
		`{"schema": 1, "overlays": [{"name": "a", "path": "/x"}, {"name": "a", "path": "/y"}]}`,
	} {
		write(t, cfg, FileName, bad, 0o644)
		if _, err := Load(cfg); err == nil {
			t.Errorf("accepted: %s", bad)
		}
	}
	for name, ok := range map[string]bool{"corp": true, "my-team2": true, "core": false, "Corp": false, "a b": false, "": false, "-x": false} {
		if ValidName(name) != ok {
			t.Errorf("ValidName(%q) = %t", name, !ok)
		}
	}
}
