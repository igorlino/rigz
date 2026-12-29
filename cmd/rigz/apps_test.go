package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/exit"
)

const appsBuiltinManifest = `{"id": "apps", "groups": {"apps": {"commands": {
  "list": {"desc": "list apps", "builtin": true}, "check": {"desc": "check apps", "builtin": true},
  "install": {"desc": "install apps", "builtin": true}, "uninstall": {"desc": "remove apps", "builtin": true},
  "validate": {"desc": "check the catalog", "builtin": true}, "bundle": {"desc": "the Brewfile", "builtin": true}}}}}`

const appsCatalog = `[
 {"key": "ghostty", "source": "cask", "package": "ghostty", "bundle": "Ghostty.app", "category": "dev", "recommended": true, "description": "a terminal"},
 {"key": "sourcegit", "source": "cask", "package": "sourcegit", "bundle": "SourceGit.app", "category": "dev", "recommended": false, "description": "a git client"},
 {"key": "amphetamine", "source": "mas", "package": "937984704", "bundle": "Amphetamine.app", "category": "utility", "recommended": true, "description": "keep awake"},
 {"key": "mdhero", "source": "cask", "package": "mdhero", "bundle": "MDHero.app", "category": "dev", "recommended": true, "description": "markdown",
  "hooks": {"check": "md-check"}, "default_handler": {"bundle_id": "com.mdhero.app", "utis": ["net.daringfireball.markdown"]}}
]`

const appsRetired = `[{"key": "quickmd", "source": "cask", "package": "b451c/quickmd/quickmd", "bundle": "QuickMD.app", "replaced_by": "mdhero", "reason": "one app for all systems"}]`

// appsRoot is a fake root whose apps module is run by the binary.
func appsRoot(t *testing.T) (string, map[string]string) {
	t.Helper()
	dir := fakeRoot(t)
	files := map[string]string{
		"modules/apps/module.json":                  appsBuiltinManifest,
		"modules/apps/data/apps.macos.json":         appsCatalog,
		"modules/apps/data/apps-retired.macos.json": appsRetired,
		"modules/apps/data/Brewfile.macos":          "brew \"jq\"\n",
	}
	for name, content := range files {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	os.Remove(filepath.Join(dir, "modules/apps/list.sh"))
	return dir, map[string]string{"RIGZ_ROOT": dir, "RIGZ_PLATFORM_OS": "macos", "XDG_STATE_HOME": t.TempDir(), "XDG_CONFIG_HOME": t.TempDir()}
}

// fakeBackend answers as modules/apps/lib/backend.sh does: installed names the
// apps that are there, with the state of each; codes is how the work on an
// app ends. It records the calls.
type fakeBackend struct {
	installed map[string]string // key -> "<hook exit code> <handler> <missing>|<note>"
	retired   map[string]bool
	codes     map[string]int
	calls     [][]string
	environ   []string
}

func (b *fakeBackend) use(t *testing.T) {
	t.Helper()
	captureAnswer = func(argv, environ []string) ([]byte, int, error) {
		b.calls = append(b.calls, argv[2:])
		var out strings.Builder
		switch argv[2] {
		case "status":
			for _, key := range argv[3:] {
				path, rc, handler, missing, note := "", "0", "none", "", ""
				if st, ok := b.installed[key]; ok {
					path = "/Applications/" + key
					head, rest, _ := strings.Cut(st, "|")
					f := strings.Fields(head)
					if len(f) >= 2 {
						rc, handler = f[0], f[1]
					}
					if len(f) >= 3 {
						missing = f[2]
					}
					note = rest
				}
				out.WriteString(strings.Join([]string{"app", key, path, rc, note, handler, missing}, unitSep) + "\n")
			}
			path := ""
			if b.retired["quickmd"] {
				path = "/Applications/QuickMD.app"
			}
			out.WriteString(strings.Join([]string{"retired", "quickmd", path}, unitSep) + "\n")
		case "hooks":
			for _, pair := range argv[3:] {
				if pair != "md-check:check" {
					out.WriteString(pair + "\n")
				}
			}
		}
		return []byte(out.String()), 0, nil
	}
	attachedAnswer = func(argv, environ []string) (int, error) {
		b.calls = append(b.calls, argv[2:])
		b.environ = environ
		results := ""
		for _, v := range environ {
			if strings.HasPrefix(v, "APPS_RESULTS=") {
				results = strings.TrimPrefix(v, "APPS_RESULTS=")
			}
		}
		var out strings.Builder
		keys := argv[3:]
		if argv[2] == "uninstall-retired" && b.retired["quickmd"] {
			keys = []string{"quickmd"}
		}
		for _, key := range keys {
			out.WriteString(key + unitSep + string(rune('0'+b.codes[key])) + "\n")
		}
		if results != "" && argv[2] != "bundle" {
			if err := os.WriteFile(results, []byte(out.String()), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		return b.codes[argv[2]], nil
	}
	t.Cleanup(func() { captureAnswer, attachedAnswer, attached = nil, nil, nil })
}

func (b *fakeBackend) has(name string) bool {
	for _, v := range b.environ {
		if v == name {
			return true
		}
	}
	return false
}

func TestAppsListAndCheck(t *testing.T) {
	_, vars := appsRoot(t)
	b := &fakeBackend{installed: map[string]string{"ghostty": "0 none", "mdhero": "0 false net.daringfireball.markdown| [ready]"}}
	b.use(t)

	c := invoke(vars, nil, "apps", "list", "-C", "dev")
	if c.code != exit.OK || strings.Contains(c.stdout, "amphetamine") || !strings.Contains(c.stdout, "ghostty           | dev           | core     | cask:ghostty                   | installed   | a terminal") ||
		!strings.Contains(c.stdout, "sourcegit         | dev           | optional | cask:sourcegit                 | missing     | a git client") {
		t.Fatalf("list -C dev: code %d\n%s%s", c.code, c.stdout, c.stderr)
	}

	c = invoke(vars, nil, "apps", "check")
	for _, want := range []string{
		"==> Checking macOS apps...",
		"  ✅  ghostty           Ghostty.app                (dev, core)\n",
		"  ℹ️  sourcegit         SourceGit.app              optional (not installed — run: rigz apps install -k sourcegit)",
		"  ❌  amphetamine       Amphetamine.app            missing (core) — run: rigz apps install -k amphetamine",
		"(dev, core) [ready] [not default for: net.daringfireball.markdown — run: rigz apps install -k mdhero]",
		"Summary: 2/4 installed (1 optional not installed) (1 problem(s)",
	} {
		if !strings.Contains(c.stdout, want) {
			t.Errorf("check: no %q in\n%s", want, c.stdout)
		}
	}
	if c.code != exit.Failed {
		t.Errorf("check with a missing core app: code %d", c.code)
	}

	// Everything in order: the optional app that is missing is a note.
	b.installed["amphetamine"] = "0 none"
	if c = invoke(vars, nil, "apps", "check"); c.code != exit.OK || !strings.Contains(c.stdout, "Summary: 3/4 installed (1 optional not installed) ✓") {
		t.Errorf("check in order: code %d\n%s", c.code, c.stdout)
	}
	// An app that a filter names is wanted, optional or not.
	if c = invoke(vars, nil, "apps", "check", "-k", "sourcegit"); c.code != exit.Failed || !strings.Contains(c.stdout, "missing (optional)") {
		t.Errorf("check -k of a missing optional app: code %d\n%s", c.code, c.stdout)
	}
	if c = invoke(vars, nil, "apps", "check", "-a"); c.code != exit.Failed {
		t.Errorf("check -a with a missing optional app: code %d", c.code)
	}
	// An app whose own check fails is there and not in order.
	b.installed["mdhero"] = "1 true| [libicu missing]"
	if c = invoke(vars, nil, "apps", "check"); c.code != exit.Failed || !strings.Contains(c.stdout, "  ❌  mdhero            MDHero.app                 (dev, core) [libicu missing] [default app for its file types]") {
		t.Errorf("check with an app that is not in order: code %d\n%s", c.code, c.stdout)
	}
	b.installed["mdhero"] = "0 unknown"
	// A retired app that is still installed is a problem, and a warning names it.
	b.retired = map[string]bool{"quickmd": true}
	c = invoke(vars, nil, "apps", "check")
	if c.code != exit.Failed || !strings.Contains(c.stderr, "quickmd") || !strings.Contains(c.stderr, "replaced by mdhero; run: rigz apps uninstall -r") ||
		!strings.Contains(c.stdout, "[default handler unknown — run: brew install duti]") {
		t.Errorf("check with a retired app: code %d\n%s%s", c.code, c.stdout, c.stderr)
	}

	c = invoke(vars, nil, "apps", "check", "-j")
	var rep appsReport
	if err := json.Unmarshal([]byte(c.stdout), &rep); err != nil {
		t.Fatalf("check -j is no JSON: %v\n%s", err, c.stdout)
	}
	if c.code != exit.Failed || rep.Summary.Total != 4 || rep.Summary.Installed != 3 || rep.Summary.MissingRequired != 0 || rep.Summary.RetiredInstalled != 1 ||
		len(rep.Retired) != 1 || !rep.Retired[0].Installed || rep.Apps[1].Required || !rep.Apps[0].Required || rep.Apps[3].DefaultHandler != nil {
		t.Errorf("check -j: code %d, %+v", c.code, rep)
	}
	b.retired = nil
	b.installed["mdhero"] = "0 true| [ready]"
	c = invoke(vars, nil, "apps", "list", "-j", "-s", "cask")
	rep = appsReport{}
	if err := json.Unmarshal([]byte(c.stdout), &rep); err != nil {
		t.Fatal(err)
	}
	if c.code != exit.OK || len(rep.Apps) != 3 || rep.Apps[2].Note == nil || *rep.Apps[2].Note != "ready" || rep.Apps[2].DefaultHandler == nil || !*rep.Apps[2].DefaultHandler || rep.Apps[0].Note != nil {
		t.Errorf("list -j -s cask: code %d, %+v", c.code, rep.Apps)
	}

	usage := []struct {
		args []string
		want string
	}{
		{[]string{"apps", "list", "-C", "games"}, `Unknown category "games" (expected: dev|utility)`},
		{[]string{"apps", "list", "-t", "bogus"}, `Unknown tier "bogus" (expected: core|optional)`},
		{[]string{"apps", "check", "-s", "winget"}, `Unknown source "winget" (expected: cask|dmg|mas)`},
		{[]string{"apps", "list", "-k", "ghostty"}, `unknown flag "-k" of apps list`},
		{[]string{"apps", "list", "--nope"}, `unknown argument "--nope"`},
		{[]string{"apps", "check", "-C"}, "-C requires a value"},
		{[]string{"apps", "uninstall"}, "uninstall needs -k <app>, -C <category>, -s <source>, or -r"},
		{[]string{"apps", "uninstall", "-r", "-k", "ghostty"}, "-r cannot be combined"},
	}
	for _, tc := range usage {
		if c := invoke(vars, nil, tc.args...); c.code != exit.Usage || !strings.Contains(c.stderr, tc.want) {
			t.Errorf("%v: code %d, stderr %q; want code 2 and %q", tc.args, c.code, c.stderr, tc.want)
		}
	}
	if c := invoke(vars, nil, "apps", "check", "-k", "nothing"); c.code != exit.Failed || !strings.Contains(c.stderr, "No matching apps found") {
		t.Errorf("a key that the catalog does not have: code %d, %q", c.code, c.stderr)
	}
}

func TestAppsInstallAndUninstall(t *testing.T) {
	_, vars := appsRoot(t)
	b := &fakeBackend{codes: map[string]int{}}
	b.use(t)
	last := func() string { return strings.Join(b.calls[len(b.calls)-2], " ") }

	// A plain install takes the core apps, and -a the optional ones too.
	c := invoke(vars, nil, "apps", "install")
	if c.code != exit.OK || last() != "install ghostty amphetamine mdhero" || !strings.Contains(c.stdout, "==> Installing macOS apps...") {
		t.Fatalf("install: code %d, backend %q\n%s%s", c.code, last(), c.stdout, c.stderr)
	}
	if !b.has("APPS_FORCE=false") || !b.has("APPS_DRY_RUN=false") || b.has("QUIT_RUNNING=true") || !b.has("RIGZ_MODULE_ID=apps") {
		t.Errorf("install: the backend got %v", b.environ)
	}
	if c = invoke(vars, nil, "apps", "install", "-a", "-n", "-f", "-Q"); c.code != exit.OK || last() != "install ghostty sourcegit amphetamine mdhero" ||
		!b.has("APPS_FORCE=true") || !b.has("APPS_DRY_RUN=true") || !b.has("QUIT_RUNNING=true") {
		t.Errorf("install -a -n -f -Q: code %d, backend %q", c.code, last())
	}
	if c = invoke(vars, nil, "apps", "install", "-s", "mas"); last() != "install amphetamine" {
		t.Errorf("install -s mas: backend %q", last())
	}

	codes := []struct {
		name   string
		codes  map[string]int
		code   int
		stdout string
	}{
		{"an app that runs is left alone", map[string]int{"ghostty": 4}, exit.Refused, "Left alone because they are running: ghostty"},
		{"an App Store app waits for a person", map[string]int{"amphetamine": 3}, exit.NeedsPerson, "Deferred Mac App Store apps: amphetamine"},
		{"waiting counts more than running", map[string]int{"amphetamine": 3, "ghostty": 4}, exit.NeedsPerson, "rigz apps install -s mas"},
		{"a failure counts most", map[string]int{"amphetamine": 3, "ghostty": 4, "mdhero": 1}, exit.Failed, "Left alone because they are running: ghostty"},
		{"another exit code is a failure", map[string]int{"mdhero": 7}, exit.Failed, ""},
	}
	for _, tc := range codes {
		b.codes = tc.codes
		if c := invoke(vars, nil, "apps", "install"); c.code != tc.code || !strings.Contains(c.stdout, tc.stdout) {
			t.Errorf("%s: code %d, want %d\n%s", tc.name, c.code, tc.code, c.stdout)
		}
	}
	// The backend stopped before it came to an app: that app did not finish.
	b.codes = map[string]int{"install": 1}
	attachedAnswer = func(argv, environ []string) (int, error) { return 1, nil }
	if c := invoke(vars, nil, "apps", "install", "-k", "ghostty"); c.code != exit.Failed {
		t.Errorf("a backend that stops: code %d", c.code)
	}
	b.use(t)

	b.codes = map[string]int{}
	b.retired = map[string]bool{"quickmd": true}
	if c := invoke(vars, nil, "apps", "install", "-k", "ghostty"); c.code != exit.OK || !strings.Contains(c.stderr, "quickmd") {
		t.Errorf("install names a retired app that is installed: code %d, %q", c.code, c.stderr)
	}
	if c := invoke(vars, nil, "apps", "install", "-k", "nothing"); c.code != exit.Failed || !strings.Contains(c.stderr, "No matching app found for filter") {
		t.Errorf("install of an unknown key: code %d, %q", c.code, c.stderr)
	}

	last = func() string { return strings.Join(b.calls[len(b.calls)-1], " ") }
	if c := invoke(vars, nil, "apps", "uninstall", "-C", "dev", "-n"); c.code != exit.OK || last() != "uninstall ghostty sourcegit mdhero" || !b.has("APPS_DRY_RUN=true") {
		t.Errorf("uninstall -C dev -n: code %d, backend %q", c.code, last())
	}
	b.codes = map[string]int{"ghostty": 4}
	if c := invoke(vars, nil, "apps", "uninstall", "-k", "ghostty"); c.code != exit.Refused || !strings.Contains(c.stdout, "Left alone because they are running: ghostty (quit them, or add -Q)") {
		t.Errorf("uninstall of a running app: code %d\n%s", c.code, c.stdout)
	}
	b.codes = map[string]int{"ghostty": 4, "mdhero": 1}
	if c := invoke(vars, nil, "apps", "uninstall", "-C", "dev"); c.code != exit.Failed {
		t.Errorf("uninstall with a failure: code %d", c.code)
	}
	b.codes = map[string]int{}
	if c := invoke(vars, nil, "apps", "uninstall", "-r"); c.code != exit.OK || last() != "uninstall-retired" || !strings.Contains(c.stdout, "==> Uninstalling retired apps...") {
		t.Errorf("uninstall -r: code %d, backend %q", c.code, last())
	}
	b.codes = map[string]int{"quickmd": 4}
	if c := invoke(vars, nil, "apps", "uninstall", "-r"); c.code != exit.Refused {
		t.Errorf("uninstall -r of a running app: code %d", c.code)
	}
}

func TestAppsValidateAndBundle(t *testing.T) {
	dir, vars := appsRoot(t)
	b := &fakeBackend{codes: map[string]int{}}
	b.use(t)
	brewfile := filepath.Join(dir, "modules/apps/data/Brewfile.macos")
	// The values that the manifest offers are compared in internal/apps; here it is left out.
	vars["COMMANDS_JSON_PATH"] = filepath.Join(dir, "no-manifest.json")

	if c := invoke(vars, nil, "apps", "bundle", "-p"); c.code != exit.OK || strings.TrimSpace(c.stdout) != brewfile {
		t.Fatalf("bundle -p: code %d, %q", c.code, c.stdout)
	}
	c := invoke(vars, nil, "apps", "validate")
	if c.code != exit.Failed || !strings.Contains(c.stderr, "is out of sync with the catalog: run rigz apps bundle -g") || !strings.Contains(c.stderr, "1 problem(s)") {
		t.Fatalf("validate with a Brewfile out of sync: code %d\n%s", c.code, c.stderr)
	}
	if c = invoke(vars, nil, "apps", "bundle", "-g", "-n"); c.code != exit.OK || !strings.Contains(c.stdout, `cask "ghostty"`) {
		t.Errorf("bundle -g -n: code %d\n%s", c.code, c.stdout)
	}
	if data, _ := os.ReadFile(brewfile); string(data) != "brew \"jq\"\n" {
		t.Error("a dry run wrote the Brewfile")
	}
	if c = invoke(vars, nil, "apps", "bundle", "-g"); c.code != exit.OK || !strings.Contains(c.stdout, "Regenerated curated apps block") {
		t.Errorf("bundle -g: code %d\n%s%s", c.code, c.stdout, c.stderr)
	}
	if c = invoke(vars, nil, "apps", "bundle", "-g"); c.code != exit.OK || !strings.Contains(c.stdout, "already matches") {
		t.Errorf("a second bundle -g: code %d\n%s", c.code, c.stdout)
	}
	if c = invoke(vars, nil, "apps", "validate"); c.code != exit.OK || !strings.Contains(c.stdout, "valid (4 apps)") {
		t.Errorf("validate: code %d\n%s%s", c.code, c.stdout, c.stderr)
	}

	// A hook that the catalog names and the backend does not have.
	catalog := filepath.Join(dir, "modules/apps/data/apps.macos.json")
	if err := os.WriteFile(catalog, []byte(strings.Replace(appsCatalog, `"check": "md-check"`, `"check": "md-check", "install": "no-such-hook"`, 1)), 0o644); err != nil {
		t.Fatal(err)
	}
	if c = invoke(vars, nil, "apps", "validate"); c.code != exit.Failed || !strings.Contains(c.stderr, "mdhero: hook 'no-such-hook' has no install handler in modules/apps/lib/hooks.macos.sh") {
		t.Errorf("validate with an unknown hook: code %d\n%s", c.code, c.stderr)
	}
	// A fault in an entry is reported with its place, and nothing else is compared.
	if err := os.WriteFile(catalog, []byte(strings.Replace(appsCatalog, `"package": "937984704"`, `"package": "amphetamine"`, 1)), 0o644); err != nil {
		t.Fatal(err)
	}
	if c = invoke(vars, nil, "apps", "validate"); c.code != exit.Failed || !strings.Contains(c.stderr, "entry 2 (amphetamine): mas package must be a numeric App Store id") {
		t.Errorf("validate with a bad entry: code %d\n%s", c.code, c.stderr)
	}
	if err := os.WriteFile(catalog, []byte(`{"not": "a list"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if c = invoke(vars, nil, "apps", "list"); c.code != exit.Failed || !strings.Contains(c.stderr, "is not a list of apps") {
		t.Errorf("a catalog that is no list: code %d\n%s", c.code, c.stderr)
	}
	if err := os.WriteFile(catalog, []byte(appsCatalog), 0o644); err != nil {
		t.Fatal(err)
	}

	// brew runs in the backend, and its exit code is that of the command.
	calls := len(b.calls)
	if c = invoke(vars, nil, "apps", "bundle", "-i", "-n"); c.code != exit.OK || !strings.Contains(c.stdout, "[dry-run] brew bundle install --file="+brewfile) || len(b.calls) != calls {
		t.Errorf("bundle -i -n: code %d\n%s", c.code, c.stdout)
	}
	b.codes = map[string]int{"bundle": 1}
	if c = invoke(vars, nil, "apps", "bundle"); c.code != exit.Failed || strings.Join(b.calls[len(b.calls)-1], " ") != "bundle check" {
		t.Errorf("bundle: code %d, backend %v", c.code, b.calls[len(b.calls)-1])
	}
}
