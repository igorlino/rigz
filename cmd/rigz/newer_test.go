package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/igorlino/rigz/internal/exit"
)

// released makes this test binary the release v, at the path self.
func released(t *testing.T, v, self string) {
	t.Helper()
	oldVersion, oldSelf, oldFeature := version, testSelf, featureDir
	version, testSelf, featureDir = v, self, filepath.Join(t.TempDir(), "none")
	t.Cleanup(func() { version, testSelf, featureDir = oldVersion, oldSelf, oldFeature })
}

// homebrew makes a prefix with a rigz 0.9.0 and a brew that answers from two
// files: "brew update" replaces the answer by the one of after. It returns the
// path of the binary and the log of the calls.
func homebrew(t *testing.T, before, after string) (self, calls string) {
	t.Helper()
	prefix, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	calls = filepath.Join(prefix, "calls")
	write := func(name, content string) {
		path := filepath.Join(prefix, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	write("before", before)
	write("after", after)
	write("Cellar/rigz/0.9.0/bin/rigz", "")
	write("bin/brew", `#!/bin/sh
cd '`+prefix+`' || exit 1
echo "$1" >>calls
case "$1" in
    update) [ -s after ] || { echo '==> Downloading' >&2; echo 'Error: no route to host' >&2; exit 1; }; echo x >updated ;;
    info) f=before; [ -e updated ] && f=after
        while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done <"$f" ;;
esac
`)
	self = filepath.Join(prefix, "bin", "rigz")
	if err := os.Symlink("../Cellar/rigz/0.9.0/bin/rigz", self); err != nil {
		t.Fatal(err)
	}
	return self, calls
}

func brewInfo(stable, installed string, outdated, pinned bool) string {
	b := map[bool]string{true: "true", false: "false"}
	return `{"formulae":[{"versions":{"stable":"` + stable + `"},"installed":[{"version":"` + installed + `"}],"outdated":` + b[outdated] + `,"pinned":` + b[pinned] + `}]}`
}

func called(path string) string {
	data, _ := os.ReadFile(path)
	return strings.Join(strings.Fields(string(data)), " ")
}

func TestUpdateNamesANewerRigz(t *testing.T) {
	current, old := brewInfo("0.9.0", "0.9.0", false, false), brewInfo("0.10.0", "0.9.0", true, false)
	const advice = "        run:\n          brew update && brew upgrade igorlino/tap/rigz\n"
	for _, c := range []struct {
		name, before, after, hook, calls string
		args                             []string
		want, not                        []string
		code                             int
	}{
		{name: "apps failed, so Homebrew fetches first", before: current, after: old, hook: "exit 1", calls: "update info", code: exit.Failed,
			want: []string{"rigz 0.9.0 -> 0.10.0 is available\n" + advice, "may fix a failure above: update it first, then run rigz update again", "1 failed."}},
		{name: "apps ran, so its data is fresh", before: old, hook: "exit 0", calls: "info", want: []string{advice, "1 ok."}, not: []string{"may fix"}},
		{name: "nothing newer", before: current, hook: "exit 0", calls: "info", not: []string{"rigz 0.9.0", "Could not"}},
		{name: "apps upgraded rigz", before: brewInfo("0.10.0", "0.10.0_1", false, false), hook: "exit 0", calls: "info",
			want: []string{"rigz 0.10.0 is installed, and the next command runs it (this run was 0.9.0)"}, not: []string{"run:"}},
		{name: "pinned", before: brewInfo("0.10.0", "0.9.0", true, true), hook: "exit 0", calls: "info", want: []string{"brew unpin igorlino/tap/rigz && brew update"}},
		{name: "no network", before: current, hook: "exit 1", calls: "update info", code: exit.Failed, want: []string{"Could not check for a newer rigz: brew update: no route to host"}},
		{name: "no network, and the old data is enough", before: old, hook: "exit 1", calls: "update info", code: exit.Failed, want: []string{advice}},
		{name: "an answer that is no version", before: brewInfo("$(id)", "0.9.0", true, false), hook: "exit 0", calls: "info", want: []string{"Could not check"}, not: []string{"$(id)"}},
		{name: "a dry run fetches nothing", before: old, args: []string{"-n"}, hook: "exit 0", calls: "info", want: []string{advice}},
		{name: "another module, so nothing is fetched", before: old, args: []string{"base"}, hook: "exit 1", calls: "info", want: []string{advice}},
		{name: "apps waits for a person, and did fetch", before: old, hook: "exit 3", calls: "info", code: exit.NeedsPerson, want: []string{advice}, not: []string{"may fix"}},
		{name: "the run is repeated with its words", before: old, args: []string{"apps"}, after: old, hook: "exit 1", calls: "update info", code: exit.Failed, want: []string{"then run rigz update apps again"}},
		{name: "quiet JSON", before: old, args: []string{"-q", "-j"}, hook: "exit 1", code: exit.Failed, not: []string{`"rigz"`}},
		{name: "quiet", before: old, args: []string{"-q"}, hook: "exit 0", not: []string{"rigz 0.9.0"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir, vars := hookRoot(t, map[string]string{"modules/apps/module.json": `{"id": "apps"}`})
			put(t, dir, "modules/apps/hooks/update.sh", c.hook)
			self, calls := homebrew(t, c.before, c.after)
			released(t, "0.9.0", self)
			got := invoke(vars, nil, append([]string{"update"}, c.args...)...)
			if got.code != c.code || called(calls) != c.calls {
				t.Errorf("code %d, want %d; brew ran %q, want %q", got.code, c.code, called(calls), c.calls)
			}
			for _, text := range c.want {
				if !strings.Contains(got.stdout, text) {
					t.Errorf("stdout lacks %q:\n%s", text, got.stdout)
				}
			}
			for _, text := range c.not {
				if strings.Contains(got.stdout, text) {
					t.Errorf("stdout has %q:\n%s", text, got.stdout)
				}
			}
		})
	}
}

// The running binary is gone when Homebrew cleaned up after the upgrade.
func TestNewerAfterCleanup(t *testing.T) {
	dir, vars := hookRoot(t, map[string]string{"modules/apps/module.json": `{"id": "apps"}`})
	self, _ := homebrew(t, brewInfo("0.10.0", "0.10.0", false, false), "")
	put(t, dir, "modules/apps/hooks/update.sh", "rm -rf '"+filepath.Join(filepath.Dir(self), "..", "Cellar", "rigz", "0.9.0")+"'")
	released(t, "0.9.0", self)
	if got := invoke(vars, nil, "update"); !strings.Contains(got.stdout, "rigz 0.10.0 is installed") {
		t.Errorf("stdout:\n%s", got.stdout)
	}
}

// doctor reads what Homebrew knows, and never asks the network.
func TestDoctorNamesANewerRigz(t *testing.T) {
	dir, vars := hookRoot(t, nil)
	put(t, dir, "modules/base/hooks/check.sh", "exit 0")
	self, calls := homebrew(t, brewInfo("0.10.0", "0.9.0", true, false), "")
	released(t, "0.9.0", self)
	got := invoke(vars, nil, "doctor")
	if got.code != exit.OK || called(calls) != "info" || !strings.Contains(got.stdout, "rigz 0.9.0 -> 0.10.0 is available") {
		t.Errorf("code %d, brew ran %q\n%s", got.code, called(calls), got.stdout)
	}
	got = invoke(vars, nil, "doctor", "-j")
	var doc struct{ Rigz *newerRigz }
	if err := json.Unmarshal([]byte(got.stdout), &doc); err != nil || doc.Rigz == nil || !doc.Rigz.Outdated || doc.Rigz.Latest != "0.10.0" || doc.Rigz.Fix == "" {
		t.Errorf("JSON (%v):\n%s", err, got.stdout)
	}

	released(t, "0.9.0", "/fake/rigz")
	testClient = answer(func(*http.Request) (*http.Response, error) {
		t.Error("doctor asked the network")
		return nil, errors.New("no")
	})
	defer func() { testClient = nil }()
	if got = invoke(vars, nil, "doctor", "-j"); strings.Contains(got.stdout, `"rigz"`) {
		t.Errorf("the binary of a release:\n%s", got.stdout)
	}
}

type answer func(*http.Request) (*http.Response, error)

func (a answer) Do(r *http.Request) (*http.Response, error) { return a(r) }

// The binary of a release and a dev container ask GitHub, and only where a hint is of use.
func TestUpdateAsksForTheRelease(t *testing.T) {
	_, vars := hookRoot(t, nil)
	asked, to := 0, ""
	testClient = answer(func(r *http.Request) (*http.Response, error) {
		asked++
		if to == "" {
			return nil, errors.New("dial tcp: no route")
		}
		next, _ := http.NewRequest(r.Method, to, nil)
		return &http.Response{StatusCode: 200, Body: http.NoBody, Request: next}, nil
	})
	defer func() { testClient = nil }()
	const tag = "https://github.com/igorlino/rigz/releases/tag/"
	for _, c := range []struct{ version, to, want string }{
		{"0.9.0", tag + "v0.10.0", "do: install the new file, as on this page: https://"},
		{"0.10.0", tag + "v0.10.0", ""},
		{"0.11.0", tag + "v0.10.0", ""},
		{"0.9.0", "", "Could not check for a newer rigz: github.com did not answer"},
		{"0.9.0", tag + "v0.10.0;id", "github.com named no release"},
		{"0.9.0", "https://example.com/igorlino/rigz/releases/tag/v0.10.0", "github.com named no release"},
	} {
		released(t, c.version, "/fake/rigz")
		to = c.to
		got := invoke(vars, nil, "update")
		silent := !strings.Contains(got.stdout, "is available") && !strings.Contains(got.stdout, "Could not check")
		if got.code != exit.OK || silent != (c.want == "") || !strings.Contains(got.stdout, c.want) {
			t.Errorf("%s with %q: code %d, want %q\n%s", c.version, c.to, got.code, c.want, got.stdout)
		}
	}

	to = tag + "v0.10.0"
	released(t, "0.9.0", "/fake/rigz")
	featureDir = t.TempDir()
	if got := invoke(vars, nil, "update"); !strings.Contains(got.stdout, "do: build the dev container again") {
		t.Errorf("dev container:\n%s", got.stdout)
	}

	asked = 0
	for name, value := range map[string]string{"RIGZ_UPDATE_CHECK": "0", "CI": "true"} {
		vars[name] = value
		invoke(vars, nil, "update")
		delete(vars, name)
	}
	released(t, "v0.1.4-17-ga410688-dirty", "/fake/rigz")
	invoke(vars, nil, "update")
	if asked != 0 {
		t.Errorf("asked %d times where the check is off", asked)
	}
}

// hangingBrew is a brew with a child that writes the file left after a second,
// when nobody stops it.
func hangingBrew(t *testing.T) (path, left string) {
	t.Helper()
	dir := t.TempDir()
	path, left = filepath.Join(dir, "brew"), filepath.Join(dir, "left")
	if err := os.WriteFile(path, []byte("#!/bin/sh\n(/bin/sleep 1; echo x >'"+left+"') &\n/bin/sleep 20\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return path, left
}

// A brew that hangs is stopped at the limit or by Ctrl-C, with what it started.
func TestBrewIsStopped(t *testing.T) {
	for want, limit := range map[string]time.Duration{"stopped after": 200 * time.Millisecond, "interrupted": time.Minute} {
		path, left := hangingBrew(t)
		if want == "interrupted" {
			// The signal is for this process alone, as brew has its own group.
			time.AfterFunc(200*time.Millisecond, func() { _ = syscall.Kill(os.Getpid(), syscall.SIGINT) })
		}
		start := time.Now()
		_, err := brew(env{environ: os.Environ}, path, limit, "update")
		if err == nil || !strings.Contains(err.Error(), want) || time.Since(start) > 5*time.Second {
			t.Errorf("%s: err %v after %s", want, err, time.Since(start))
		}
		time.Sleep(1200 * time.Millisecond)
		if _, err := os.Stat(left); err == nil {
			t.Errorf("%s: a child of brew went on", want)
		}
	}
}
