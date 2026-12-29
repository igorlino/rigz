package main

import (
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/igorlino/rigz/internal/exit"
)

func TestPkg(t *testing.T) {
	body := "#!/bin/sh\necho installed\n"
	hash := sha256.Sum256([]byte(body))
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/bad.sh") {
			_, _ = w.Write([]byte("something else"))
			return
		}
		_, _ = w.Write([]byte(body))
	}))
	defer srv.Close()
	testClient = srv.Client()
	defer func() { testClient = nil }()

	dir := fakeRoot(t)
	sum := hex.EncodeToString(hash[:])
	downloads := `{"downloads": {
  "installer": {"version": "v1.2.3", "files": {"any": {"url": "` + srv.URL + `/v1.2.3/install.sh", "sha256": "` + sum + `"}}},
  "changed": {"version": "v1.2.3", "files": {"any": {"url": "` + srv.URL + `/v1.2.3/bad.sh", "sha256": "` + sum + `"}}},
  "linux-only": {"version": "v2", "arch": ["amd64"], "files": {"linux/amd64": {"url": "` + srv.URL + `/v2/tool.deb", "sha256": "` + sum + `"}}},
  "moving": {"version": "latest", "files": {"any": {"url": "` + srv.URL + `/latest/install.sh", "sha256": "` + sum + `"}}}}}`
	data := filepath.Join(dir, "modules", "tool-git", "data")
	if err := os.MkdirAll(data, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(data, "downloads.json"), []byte(downloads), 0o644); err != nil {
		t.Fatal(err)
	}
	cache := t.TempDir()
	vars := map[string]string{"RIGZ_ROOT": dir, "XDG_CACHE_HOME": cache, "XDG_STATE_HOME": t.TempDir(), "XDG_CONFIG_HOME": t.TempDir(),
		"RIGZ_PLATFORM_OS": "macos", "RIGZ_PLATFORM_ARCH": "arm64"}
	with := func(extra ...string) map[string]string {
		out := map[string]string{}
		for k, v := range vars {
			out[k] = v
		}
		for i := 0; i+1 < len(extra); i += 2 {
			out[extra[i]] = extra[i+1]
		}
		return out
	}

	c := invoke(vars, nil, "pkg", "fetch", "installer", "-m", "tool-git")
	want := filepath.Join(cache, "rigz", "downloads", sum, "install.sh")
	if c.code != exit.OK || strings.TrimSpace(c.stdout) != want {
		t.Fatalf("fetch: code %d, stdout %q, stderr %q; want the path %s", c.code, c.stdout, c.stderr, want)
	}
	if got, _ := os.ReadFile(want); string(got) != body {
		t.Fatalf("the cached file holds %q", got)
	}
	// A script names only the id: rigz gave it the module.
	c = invoke(with("RIGZ_MODULE_ID", "tool-git"), nil, "pkg", "version", "installer")
	if c.code != exit.OK || c.stdout != "v1.2.3\n" {
		t.Fatalf("version: code %d, stdout %q, stderr %q", c.code, c.stdout, c.stderr)
	}

	cases := []struct {
		name   string
		vars   map[string]string
		args   []string
		code   int
		stderr string
	}{
		{"a file that is not the pinned one", vars, []string{"pkg", "fetch", "changed", "-m", "tool-git"}, exit.Failed, "does not match its pinned sha256"},
		{"no file for this system", vars, []string{"pkg", "fetch", "linux-only", "-m", "tool-git"}, exit.Refused, "no file for macos/arm64"},
		{"a pin that is not fixed", vars, []string{"pkg", "fetch", "moving", "-m", "tool-git"}, exit.Failed, "is not valid"},
		{"an unknown download", vars, []string{"pkg", "fetch", "nothing", "-m", "tool-git"}, exit.Usage, "pins no download"},
		{"an unknown module", vars, []string{"pkg", "fetch", "installer", "-m", "nope"}, exit.Usage, "unknown module"},
		{"no module", vars, []string{"pkg", "fetch", "installer"}, exit.Usage, "usage: rigz pkg fetch"},
		{"an unknown flag", vars, []string{"pkg", "fetch", "installer", "--force"}, exit.Usage, "unknown flag"},
		{"an unknown command", vars, []string{"pkg", "install"}, exit.Usage, "unknown command"},
	}
	for _, tc := range cases {
		c := invoke(tc.vars, nil, tc.args...)
		if c.code != tc.code || !strings.Contains(c.stderr, tc.stderr) || c.stdout != "" {
			t.Errorf("%s: code %d, stdout %q, stderr %q; want code %d and %q", tc.name, c.code, c.stdout, c.stderr, tc.code, tc.stderr)
		}
	}
	if left, _ := os.ReadDir(filepath.Join(cache, "rigz", "downloads", sum)); len(left) != 1 {
		t.Errorf("the cache holds %d files, want the one good file", len(left))
	}

	c = invoke(with("RIGZ_PLATFORM_OS", "linux", "RIGZ_PLATFORM_ARCH", "amd64"), nil, "pkg", "fetch", "linux-only", "-m", "tool-git")
	if c.code != exit.OK || !strings.HasSuffix(strings.TrimSpace(c.stdout), "/tool.deb") {
		t.Errorf("the pair of the system: code %d, stdout %q, stderr %q", c.code, c.stdout, c.stderr)
	}
	c = invoke(vars, nil, "pkg", "list")
	if c.code != exit.OK || !strings.Contains(c.stdout, "installer") || !strings.Contains(c.stdout, "linux/amd64") {
		t.Errorf("list: code %d, stdout %q, stderr %q", c.code, c.stdout, c.stderr)
	}
	if c = invoke(vars, nil, "pkg"); c.code != exit.OK || !strings.Contains(c.stdout, "rigz pkg fetch <id>") {
		t.Errorf("usage: code %d, stdout %q", c.code, c.stdout)
	}
}
