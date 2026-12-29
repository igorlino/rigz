package apps

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/datalist"
)

const hash = "f935d1d65c6ecc947c1d4e49f8853907f6cb83f3d1f9bad3bebe593dfad421b7"

// write builds a catalog of a system in a folder and returns its paths.
func write(t *testing.T, system, appsJSON, retiredJSON string) Paths {
	t.Helper()
	dir := t.TempDir()
	p := Paths{Apps: filepath.Join(dir, "apps.json"), Retired: filepath.Join(dir, "retired.json"),
		Brewfile: filepath.Join(dir, "Brewfile"), Manifest: filepath.Join(dir, "module.json")}
	if err := os.WriteFile(p.Apps, []byte(appsJSON), 0o644); err != nil {
		t.Fatal(err)
	}
	if retiredJSON != "" {
		if err := os.WriteFile(p.Retired, []byte(retiredJSON), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return p
}

const macApps = `[
 {"key": "ghostty", "source": "cask", "package": "ghostty", "bundle": "Ghostty.app", "category": "dev", "recommended": true, "description": "a terminal"},
 {"key": "sourcegit", "source": "cask", "package": "sourcegit", "bundle": "SourceGit.app", "category": "dev", "recommended": false, "description": "a git client"},
 {"key": "amphetamine", "source": "mas", "package": "937984704", "bundle": "Amphetamine.app", "category": "utility", "recommended": true, "description": "keep awake"},
 {"key": "peazip", "source": "dmg", "package": "peazip/PeaZip", "bundle": "PeaZip.app", "category": "utility", "recommended": true, "description": "archives",
  "hooks": {"install": "peazip-quick-actions", "check": "peazip-quick-actions"},
  "default_handler": {"bundle_id": "com.peazip.peazip", "utis": ["public.zip-archive"]},
  "download": {"version": "11.5.0", "files": {
    "macos/arm64": {"url": "https://example.com/11.5.0/peazip.aarch64.dmg", "sha256": "` + hash + `"},
    "macos/amd64": {"url": "https://example.com/11.5.0/peazip.x86_64.dmg", "sha256": "` + hash + `"}}}},
 {"key": "telegram", "source": "cask", "package": "telegram", "bundle": "Telegram.app", "category": "communication", "recommended": true, "description": "chat"}
]`

func load(t *testing.T, system, appsJSON, retiredJSON string) *Catalog {
	t.Helper()
	c, err := Load(write(t, system, appsJSON, retiredJSON), system)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestLoad(t *testing.T) {
	c := load(t, "macos", macApps, "")
	if len(c.Apps) != 5 || len(c.Retired) != 0 {
		t.Fatalf("apps %d, retired %d", len(c.Apps), len(c.Retired))
	}
	if got := strings.Join(c.Categories(), "|"); got != "communication|dev|utility" {
		t.Errorf("categories = %s", got)
	}
	if p := c.Problems(); len(p) != 0 {
		t.Errorf("a valid catalog has problems: %v", p)
	}
	for name, text := range map[string]string{
		"an empty list":    `[]`,
		"an object":        `{"key": "x"}`,
		"an unknown field": `[{"key": "x", "asset_suffix": "y"}]`,
		"no JSON":          `nope`,
	} {
		if _, err := Load(write(t, "macos", text, ""), "macos"); err == nil {
			t.Errorf("%s was loaded", name)
		}
	}
	if _, err := Load(Paths{Apps: filepath.Join(t.TempDir(), "none.json")}, "macos"); err == nil || !strings.Contains(err.Error(), "not found") {
		t.Errorf("a missing catalog: %v", err)
	}
}

func TestMatchAndRequired(t *testing.T) {
	c := load(t, "macos", macApps, "")
	keys := func(f Filter, required bool) string {
		var out []string
		for _, a := range c.Match(f) {
			if !required || f.Required(a) {
				out = append(out, a.Key)
			}
		}
		return strings.Join(out, " ")
	}
	cases := []struct {
		name     string
		f        Filter
		required bool
		want     string
	}{
		{"everything", Filter{}, false, "ghostty sourcegit amphetamine peazip telegram"},
		{"what a plain install takes: the core apps", Filter{}, true, "ghostty amphetamine peazip telegram"},
		{"all", Filter{All: true}, true, "ghostty sourcegit amphetamine peazip telegram"},
		{"a category takes its optional apps too", Filter{Category: "dev"}, true, "ghostty sourcegit"},
		{"a tier", Filter{Tier: "optional"}, true, "sourcegit"},
		{"a key", Filter{Key: "sourcegit"}, true, "sourcegit"},
		{"a source alone does not ask for the optional apps", Filter{Source: "cask"}, true, "ghostty telegram"},
		{"a source", Filter{Source: "mas"}, false, "amphetamine"},
		{"no match", Filter{Key: "nothing"}, false, ""},
	}
	for _, tc := range cases {
		if got := keys(tc.f, tc.required); got != tc.want {
			t.Errorf("%s: %q, want %q", tc.name, got, tc.want)
		}
	}
	for _, f := range []Filter{{Category: "games"}, {Tier: "extra"}, {Source: "winget"}} {
		if err := c.Check(f); err == nil {
			t.Errorf("the filter %+v was accepted", f)
		}
	}
	if err := c.Check(Filter{Category: "dev", Tier: "core", Source: "dmg", Key: "anything"}); err != nil {
		t.Errorf("a valid filter: %v", err)
	}
}

func TestProblems(t *testing.T) {
	entry := func(fields string) string {
		return `[{"key": "app", "category": "dev", "recommended": true, "description": "d", ` + fields + `}]`
	}
	download := `"download": {"version": "1.0", "arch": ["amd64"], "files": {"linux/amd64": {"url": "https://example.com/1.0/a.deb", "sha256": "` + hash + `"}}}`
	cases := []struct {
		name, system, apps, retired, want string
	}{
		{"a cask", "macos", entry(`"source": "cask", "package": "owner/tap/app", "bundle": "App.app"`), "", ""},
		{"a winget app with a process", "linux", entry(`"source": "winget", "package": "Microsoft.WindowsTerminal", "bundle": "wt.exe", "process": "WindowsTerminal.exe"`), "", ""},
		{"a pinned deb", "linux", entry(`"source": "deb", "package": "md-hero", "bundle": "mdhero", ` + download), "", ""},
		{"a source of the other system", "linux", entry(`"source": "cask", "package": "app", "bundle": "App.app"`), "", "unknown source cask (winget|deb)"},
		{"a bundle without .app", "macos", entry(`"source": "cask", "package": "app", "bundle": "App"`), "", "bundle must end with .app"},
		{"a mas id that is no number", "macos", entry(`"source": "mas", "package": "app", "bundle": "App.app"`), "", "mas package must be a numeric App Store id"},
		{"a winget id with a flag in it", "linux", entry(`"source": "winget", "package": "A.B --override x", "bundle": "a.exe"`), "", "winget package must be"},
		{"a cask name that is a flag", "macos", entry(`"source": "cask", "package": "--force", "bundle": "App.app"`), "", "cask package must be"},
		{"a deb without a download", "linux", entry(`"source": "deb", "package": "app", "bundle": "app"`), "", "deb apps need download"},
		{"a deb bundle that is a Windows program", "linux", entry(`"source": "deb", "package": "app", "bundle": "app.exe", ` + download), "", "deb bundle must not end with .exe"},
		{"a download for a cask", "macos", entry(`"source": "cask", "package": "app", "bundle": "App.app", ` + download), "", "download is only for the sources that install a pinned file"},
		{"a download without a hash", "linux", entry(`"source": "deb", "package": "app", "bundle": "app", "download": {"version": "1", "arch": ["amd64"], "files": {"linux/amd64": {"url": "https://example.com/1/a.deb"}}}`), "", "sha256 must be 64 lowercase hex digits"},
		{"a download that follows the newest release", "linux", entry(`"source": "deb", "package": "app", "bundle": "app", "download": {"version": "latest", "arch": ["amd64"], "files": {"linux/amd64": {"url": "https://example.com/1/a.deb", "sha256": "` + hash + `"}}}`), "", "is not fixed"},
		{"a download for one architecture only", "macos", entry(`"source": "dmg", "package": "app", "bundle": "App.app", "download": {"version": "1", "files": {"macos/arm64": {"url": "https://example.com/1/a.dmg", "sha256": "` + hash + `"}}}`), "", "no file for macos/amd64"},
		{"a download of the other system", "macos", entry(`"source": "dmg", "package": "app", "bundle": "App.app", ` + download), "", "is not for macos"},
		{"a process for a deb", "linux", entry(`"source": "deb", "package": "app", "bundle": "app", "process": "app.exe", ` + download), "", "process is only used for winget apps"},
		{"an unknown hook phase", "macos", entry(`"source": "cask", "package": "app", "bundle": "App.app", "hooks": {"update": "x"}`), "", "hooks must map install|uninstall|check"},
		{"a default handler without a type", "macos", entry(`"source": "cask", "package": "app", "bundle": "App.app", "default_handler": {"bundle_id": "com.app", "utis": []}`), "", "default_handler.utis must be a non-empty array"},
		{"a default handler with a flag as its id", "macos", entry(`"source": "cask", "package": "app", "bundle": "App.app", "default_handler": {"bundle_id": "-s", "utis": ["public.text"]}`), "", "default_handler.bundle_id"},
		{"a key in upper case", "macos", `[{"key": "App", "source": "cask", "package": "app", "bundle": "App.app", "category": "dev", "recommended": true, "description": "d"}]`, "", "key must match"},
		{"no recommended", "macos", `[{"key": "app", "source": "cask", "package": "app", "bundle": "App.app", "category": "dev", "description": "d"}]`, "", "recommended must be true or false"},
		{"no description", "macos", `[{"key": "app", "source": "cask", "package": "app", "bundle": "App.app", "category": "dev", "recommended": true}]`, "", "missing or empty field description"},
		{"a retired app that is still listed", "macos", entry(`"source": "cask", "package": "app", "bundle": "App.app"`),
			`[{"key": "app", "source": "cask", "package": "old", "bundle": "Old.app", "replaced_by": "app", "reason": "r"}]`, "still listed in"},
		{"a retired app replaced by nothing known", "macos", entry(`"source": "cask", "package": "app", "bundle": "App.app"`),
			`[{"key": "old", "source": "cask", "package": "old", "bundle": "Old.app", "replaced_by": "gone", "reason": "r"}]`, "replaced_by gone is not a key"},
		{"a retired app without a reason", "macos", entry(`"source": "cask", "package": "app", "bundle": "App.app"`),
			`[{"key": "old", "source": "cask", "package": "old", "bundle": "Old.app", "replaced_by": "app"}]`, "missing or empty field reason"},
	}
	for _, tc := range cases {
		got := load(t, tc.system, tc.apps, tc.retired).Problems()
		switch {
		case tc.want == "" && len(got) != 0:
			t.Errorf("%s: problems %v, want none", tc.name, got)
		case tc.want != "" && (len(got) != 1 || !strings.Contains(got[0], tc.want)):
			t.Errorf("%s: problems %v, want one with %q", tc.name, got, tc.want)
		}
	}
	twice := `[{"key": "app", "source": "cask", "package": "a", "bundle": "A.app", "category": "dev", "recommended": true, "description": "d"},
	 {"key": "app", "source": "cask", "package": "b", "bundle": "B.app", "category": "dev", "recommended": true, "description": "d"}]`
	if got := load(t, "macos", twice, "").Problems(); len(got) != 1 || got[0] != "duplicate key: app" {
		t.Errorf("a key that is there twice: %v", got)
	}
}

func TestBrewfile(t *testing.T) {
	c := load(t, "macos", macApps, `[{"key": "quickmd", "source": "cask", "package": "b451c/quickmd/quickmd", "bundle": "QuickMD.app", "replaced_by": "ghostty", "reason": "r"}]`)
	want := `# ── Developer Desktop Apps ──
cask "ghostty"
cask "sourcegit"

# ── Productivity & Window/Display Utilities ──
mas "Amphetamine", id: 937984704

# ── Communication & Media ──
cask "telegram"`
	if got := c.Block(); got != want {
		t.Fatalf("block:\n%s\nwant:\n%s", got, want)
	}
	begin := BlockBegin("macos")
	file := "brew \"jq\"\n\n" + begin + "\ncask \"old\"\n" + BlockEnd + "\nbrew \"gh\"\n"
	rendered := c.Render(file)
	if rendered != "brew \"jq\"\n\n"+begin+"\n"+want+"\n"+BlockEnd+"\nbrew \"gh\"\n" {
		t.Fatalf("rendered:\n%s", rendered)
	}
	if got := c.Render(rendered); got != rendered {
		t.Error("a second render changes the file")
	}
	if got := c.Render("brew \"jq\"\n"); got != "brew \"jq\"\n\n"+begin+"\n"+want+"\n"+BlockEnd+"\n" {
		t.Errorf("without the markers the block goes to the end:\n%s", got)
	}
	if p := c.BrewfileProblems(rendered); len(p) != 0 {
		t.Errorf("a file in sync has problems: %v", p)
	}
	if p := c.BrewfileProblems(file); len(p) != 1 || !strings.Contains(p[0], "out of sync") {
		t.Errorf("a file out of sync: %v", p)
	}
	if p := c.BrewfileProblems(rendered + "cask \"b451c/quickmd/quickmd\"\n"); len(p) != 1 || !strings.Contains(p[0], "retired app quickmd") {
		t.Errorf("a retired app in the file: %v", p)
	}

	linux := load(t, "linux", `[
	 {"key": "vscode", "source": "winget", "package": "Microsoft.VisualStudioCode", "bundle": "Code.exe", "category": "dev", "recommended": true, "description": "d"},
	 {"key": "gitkraken", "source": "deb", "package": "gitkraken", "bundle": "gitkraken", "category": "dev", "recommended": true, "description": "d",
	  "download": {"version": "1", "arch": ["amd64"], "files": {"linux/amd64": {"url": "https://example.com/1/g.deb", "sha256": "`+hash+`"}}}}]`, "")
	wantLinux := "# ── Developer Desktop Apps (Windows Host via winget & WSLg .deb) ──\n# winget \"Microsoft.VisualStudioCode\" # vscode: Code.exe\n# deb \"gitkraken\" # gitkraken: gitkraken"
	if got := linux.Block(); got != wantLinux {
		t.Errorf("linux block:\n%s", got)
	}
}

func TestManifestProblems(t *testing.T) {
	p := write(t, "macos", macApps, "")
	c, err := Load(p, "macos")
	if err != nil {
		t.Fatal(err)
	}
	arg := func(name, values string) string { return `{"name": "` + name + `", "values": [` + values + `]}` }
	keys := `"amphetamine", "ghostty", "peazip", "sourcegit", "telegram"`
	manifest := func(category, source, key string) string {
		filters := arg("-C, --category <cat>", category) + "," + arg("-t, --tier", `"core", "optional"`) + "," + arg("-s, --source <src>", source)
		withKey := filters + "," + arg("-k, --key <app>", key)
		return `{"groups": {"apps": {"commands": {
		 "list": {"systems": {"macos": {"args": [` + filters + `]}, "linux": {"args": []}}},
		 "check": {"systems": {"macos": {"args": [` + withKey + `]}}},
		 "install": {"systems": {"macos": {"args": [` + withKey + `]}}},
		 "uninstall": {"systems": {"macos": {"args": [` + arg("-C, --category <cat>", category) + "," + arg("-s, --source <src>", source) + "," + arg("-k, --key <app>", key) + `]}}}}}}}`
	}
	run := func(text string) []string {
		if err := os.WriteFile(p.Manifest, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
		got, err := c.ManifestProblems(p.Manifest)
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	if got := run(manifest(`"communication", "dev", "utility"`, `"mas", "dmg", "cask"`, keys)); len(got) != 0 {
		t.Errorf("a manifest that matches: %v", got)
	}
	if got := run(manifest(`"dev", "utility"`, `"mas", "dmg", "cask"`, keys)); len(got) != 4 || !strings.Contains(got[0], "-C values (dev|utility) differ") {
		t.Errorf("a missing category: %v", got)
	}
	if got := run(manifest(`"communication", "dev", "utility"`, `"mas", "cask"`, keys)); len(got) != 4 || !strings.Contains(got[0], "-s values") {
		t.Errorf("a missing source: %v", got)
	}
	if got := run(manifest(`"communication", "dev", "utility"`, `"mas", "dmg", "cask"`, `"ghostty"`)); len(got) != 3 || !strings.Contains(got[0], "-k values differ") {
		t.Errorf("missing keys: %v", got)
	}
	if got, err := c.ManifestProblems(filepath.Join(t.TempDir(), "none.json")); err != nil || got != nil {
		t.Errorf("a manifest that is not there: %v %v", got, err)
	}
}

// The catalogs of this repository are valid, their Brewfiles hold the block
// that the catalog gives, and the manifest offers the values of the catalog.
func TestRepositoryCatalogs(t *testing.T) {
	root := filepath.Join("..", "..")
	for _, system := range []string{"macos", "linux"} {
		p := DefaultPaths(root, system, func(string) string { return "" })
		c, err := Load(p, system)
		if err != nil {
			t.Errorf("%s: %v", system, err)
			continue
		}
		for _, problem := range c.Problems() {
			t.Errorf("%s: %s", p.Apps, problem)
		}
		brewfile, err := os.ReadFile(p.Brewfile)
		if err != nil {
			t.Errorf("%s: %v", system, err)
			continue
		}
		for _, problem := range c.BrewfileProblems(string(brewfile)) {
			t.Errorf("%s: %s", system, problem)
		}
		problems, err := c.ManifestProblems(p.Manifest)
		if err != nil {
			t.Errorf("%s: %v", system, err)
		}
		for _, problem := range problems {
			t.Errorf("%s: %s", system, problem)
		}
	}
}

// An overlay adds an entry, puts one in the place of an entry with the same
// key, or leaves one out. The Brewfile of rigz and its manifest stay about the
// entries of rigz, and an entry of an overlay is checked before any use.
func TestOverlayEntries(t *testing.T) {
	dir := t.TempDir()
	base := `[
	  {"key": "one", "source": "cask", "package": "one", "bundle": "One.app", "category": "dev", "recommended": true, "description": "One"},
	  {"key": "two", "source": "cask", "package": "two", "bundle": "Two.app", "category": "dev", "recommended": true, "description": "Two"}]`
	extra := `{"apps": [
	  {"key": "two", "source": "cask", "package": "two-corp", "bundle": "Two.app", "category": "dev", "recommended": false, "description": "Two, corporate"},
	  {"key": "three", "source": "cask", "package": "three", "bundle": "Three.app", "category": "dev", "recommended": true, "description": "Three"}],
	  "skip": ["one"]}`
	write := func(name, content string) string {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
		return path
	}
	p := Paths{Apps: write("apps.json", base), Retired: filepath.Join(dir, "none"), Extra: []Extra{{Overlay: "corp", File: write("extra.json", extra)}}}
	c, err := Load(p, "macos")
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(c.Keys(), " "); got != "three two" {
		t.Errorf("keys: %s", got)
	}
	if a, _ := c.Find("two"); a.Package != "two-corp" || a.Overlay != "corp" || a.Tier() != "optional" {
		t.Errorf("the entry of the overlay did not take the place: %+v", a)
	}
	if block := c.Block(); !strings.Contains(block, `cask "one"`) || strings.Contains(block, "three") || strings.Contains(block, "two-corp") {
		t.Errorf("the block of the Brewfile is not that of rigz alone:\n%s", block)
	}
	for name, bad := range map[string]string{
		"a package that reads as a flag": `{"apps": [{"key": "x", "source": "cask", "package": "--force", "bundle": "X.app", "category": "dev", "recommended": false, "description": "x"}]}`,
		"an unknown field":               `{"apps": [], "remove": ["one"]}`,
		"a list":                         `[]`,
	} {
		p.Extra = []Extra{{Overlay: "corp", File: write("bad.json", bad)}}
		if _, err := Load(p, "macos"); err == nil {
			t.Errorf("%s was accepted", name)
		}
	}
	// A key to leave out that the catalog does not have is a note: rigz can
	// retire an app that an overlay left out, and the rest of the file counts.
	p.Extra = []Extra{{Overlay: "corp", File: write("gone.json", `{"skip": ["nine", "one"]}`)}}
	c, err = Load(p, "macos")
	if err != nil || strings.Join(c.Keys(), " ") != "two" || len(c.Notes) != 1 || !strings.Contains(c.Notes[0], `"skip" names "nine"`) {
		t.Errorf("a key that is not there: keys %v, notes %q, err %v", c.Keys(), c.Notes, err)
	}
	// An app of rigz that changes under the app of an overlay is named.
	p.Seen = datalist.Seen{}
	p.Extra = []Extra{{Overlay: "corp", File: write("extra.json", extra)}}
	if c, err = Load(p, "macos"); err != nil || len(c.Notes) != 0 {
		t.Fatalf("the first read: %q %v", c.Notes, err)
	}
	p.Apps = write("apps.json", strings.Replace(base, `"package": "two"`, `"package": "two-next"`, 1))
	if c, err = Load(p, "macos"); err != nil || len(c.Notes) != 1 || !strings.Contains(c.Notes[0], `the entry "two" of rigz changed since`) {
		t.Errorf("after a change of rigz: %q %v", c.Notes, err)
	}
}
