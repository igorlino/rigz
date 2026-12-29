package migrate

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestStripStartup(t *testing.T) {
	text := strings.Join([]string{
		"export EDITOR=vim",
		"# eza aliases (managed by toolz)",
		oldBlockStart,
		"unalias tz s-claude s-agy 2>/dev/null || true",
		"unalias tz pj gk s-claude 2>/dev/null || true",
		`tz() { "$HOME/.local/bin/tz" "$@"; }`,
		`sbx-copilot() { bash "/x/scripts/ai/copilot.sh" -r -s sbx "$@"; }`,
		"alias pj='cd ~/projects'",
		`command -v justz >/dev/null 2>&1 && eval "$(justz completions zsh)"`,
		"alias tzx='mine'",
		"tzdata() { :; }",
		"",
	}, "\n")
	got, removed := StripStartup(text)
	want := "export EDITOR=vim\n# eza aliases (managed by toolz)\nalias tzx='mine'\ntzdata() { :; }\n"
	if got != want || removed != 7 {
		t.Errorf("removed %d lines, left:\n%s", removed, got)
	}
	if again, n := StripStartup(got); again != got || n != 0 {
		t.Errorf("a second strip removed %d lines", n)
	}
}

func TestOldShim(t *testing.T) {
	dir := t.TempDir()
	write := func(name, body string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	write("s-claude", "#!/usr/bin/env bash\nexec bash \"/old/scripts/ai/claude.sh\" -r -s seatbelt \"$@\"\n")
	write("tz", "#!/bin/sh\n# managed by justz\nexec justz --as tz \"$@\"\n")
	// The help shim that justz writes for the suffix "h".
	write("tzh", "#!/bin/sh\n# managed by justz; remove it with: justz shim remove tzh\nexec justz --as tzh \"$@\"\n")
	write("pj", "#!/bin/sh\nexec justz --as tzx \"$@\"\n")
	write("s-codex", "#!/usr/bin/env bash\n# managed by rigz\nexec rigz ai codex -r -s seatbelt \"$@\"\n")
	write("sbx-claude", "#!/usr/bin/env bash\necho mine\n")
	write("gk", "#!/usr/bin/env bash\necho my gk\n")
	if err := os.Symlink(filepath.Join(dir, "s-claude"), filepath.Join(dir, "s-agy")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/usr/bin/true", filepath.Join(dir, "sbx-agy")); err != nil {
		t.Fatal(err)
	}
	for name, want := range map[string]bool{
		"s-claude": true, "tz": true, "tzh": true, "s-agy": true,
		"s-codex": false, "sbx-claude": false, "gk": false, "sbx-agy": false, "pj": false,
	} {
		if got := oldShim(dir, name); got != want {
			t.Errorf("oldShim(%s) = %v, want %v", name, got, want)
		}
	}
}

func TestApplyKeepsAndNeverOverwrites(t *testing.T) {
	dir := t.TempDir()
	p := Places{
		OldConfig: filepath.Join(dir, "config", "tz"), NewConfig: filepath.Join(dir, "config", "rigz"),
		OldState: filepath.Join(dir, "state", "tz"), NewState: filepath.Join(dir, "state", "rigz"),
		OldCache: filepath.Join(dir, "cache", "tz"), ShimDir: filepath.Join(dir, "bin"),
		Startup: filepath.Join(dir, "zshrc"), Kept: filepath.Join(dir, "kept"),
	}
	for path, body := range map[string]string{
		filepath.Join(p.OldConfig, "a.json"): "old a",
		filepath.Join(p.OldConfig, "b.json"): "old b",
		filepath.Join(p.NewConfig, "b.json"): "new b",
		p.Startup:                            oldBlockStart + "\nkeep me\n",
	} {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o640); err != nil {
			t.Fatal(err)
		}
	}
	items, err := Find(p, []string{"TZ_B", "TZ_A"}, func(s string) string { return "RIGZ_" + strings.TrimPrefix(s, "TZ_") })
	if err != nil {
		t.Fatal(err)
	}
	if Todo(items) != 2 || items[len(items)-2].From != "TZ_A" {
		t.Fatalf("items: %+v", items)
	}
	if err := Apply(p, items); err != nil {
		t.Fatal(err)
	}
	read := func(path string) string {
		data, _ := os.ReadFile(path)
		return string(data)
	}
	if read(filepath.Join(p.NewConfig, "a.json")) != "old a" || read(filepath.Join(p.NewConfig, "b.json")) != "new b" || read(filepath.Join(p.OldConfig, "a.json")) != "old a" {
		t.Error("a copy wrote over a file, or an old file is gone")
	}
	if read(p.Startup) != "keep me\n" || read(filepath.Join(p.Kept, "zshrc")) != oldBlockStart+"\nkeep me\n" {
		t.Errorf("startup %q, kept %q", read(p.Startup), read(filepath.Join(p.Kept, "zshrc")))
	}
	if info, err := os.Stat(filepath.Join(p.NewConfig, "a.json")); err != nil || info.Mode().Perm() != 0o640 {
		t.Errorf("the mode of the copy: %v %v", info, err)
	}
	again, err := Find(p, nil, nil)
	if err != nil || Todo(again) != 0 {
		t.Errorf("after the migration %d items are left to do (%v)", Todo(again), err)
	}
}
