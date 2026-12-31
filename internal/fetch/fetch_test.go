package fetch

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func sum(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

func TestGetVerifiesAndCaches(t *testing.T) {
	hits := 0
	body := "the file"
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits++
		if r.URL.Path == "/gone" {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write([]byte(body))
	}))
	defer srv.Close()
	cache := t.TempDir()
	ctx := context.Background()

	good := File{URL: srv.URL + "/v1/tool%20one.bin", SHA256: sum(body), Size: int64(len(body))}
	got, err := Get(ctx, srv.Client(), cache, good)
	if err != nil {
		t.Fatal(err)
	}
	want := filepath.Join(cache, "downloads", good.SHA256, "tool one.bin")
	if got != want {
		t.Fatalf("path = %s, want %s", got, want)
	}
	if data, _ := os.ReadFile(got); string(data) != body {
		t.Fatalf("content = %q", data)
	}
	if _, err := Get(ctx, srv.Client(), cache, good); err != nil || hits != 1 {
		t.Fatalf("second call: err=%v hits=%d, want the cached file and no request", err, hits)
	}

	// A cached file that changed is downloaded again.
	if err := os.WriteFile(got, []byte("tampered"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := Get(ctx, srv.Client(), cache, good); err != nil || hits != 2 {
		t.Fatalf("after a change: err=%v hits=%d", err, hits)
	}

	wrong := File{URL: srv.URL + "/v1/other.bin", SHA256: sum("another file")}
	if _, err := Get(ctx, srv.Client(), cache, wrong); !errors.Is(err, ErrMismatch) {
		t.Fatalf("wrong hash: err = %v, want ErrMismatch", err)
	}
	left, _ := os.ReadDir(filepath.Join(cache, "downloads", wrong.SHA256))
	if len(left) != 0 {
		t.Fatalf("a file with a wrong hash was kept: %v", left)
	}

	size := File{URL: srv.URL + "/v1/size.bin", SHA256: sum(body), Size: 3}
	if _, err := Get(ctx, srv.Client(), cache, size); !errors.Is(err, ErrMismatch) {
		t.Fatalf("wrong size: err = %v, want ErrMismatch", err)
	}
	if _, err := Get(ctx, srv.Client(), cache, File{URL: srv.URL + "/gone", SHA256: sum("x"), Name: "gone.bin"}); err == nil || !strings.Contains(err.Error(), "404") {
		t.Fatalf("missing file: err = %v", err)
	}
	if _, err := Get(ctx, srv.Client(), cache, File{URL: "http://example.com/a.bin", SHA256: sum("y")}); err == nil {
		t.Fatal("a plain http address was accepted")
	}
	if _, err := Get(ctx, srv.Client(), cache, File{URL: srv.URL + "/a.bin"}); err == nil {
		t.Fatal("a file without a hash was accepted")
	}
}

func TestClientRefusesPlainRedirect(t *testing.T) {
	plain := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("x"))
	}))
	defer plain.Close()
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, plain.URL+"/a.bin", http.StatusFound)
	}))
	defer srv.Close()
	client := NewClient()
	client.Transport = srv.Client().Transport
	_, err := Get(context.Background(), client, t.TempDir(), File{URL: srv.URL + "/a.bin", SHA256: sum("x")})
	if err == nil || !strings.Contains(err.Error(), "not https") {
		t.Fatalf("err = %v, want a refused redirect", err)
	}
}

func TestProblems(t *testing.T) {
	h := sum("x")
	file := func(u string) File { return File{URL: u, SHA256: h} }
	cases := []struct {
		name string
		d    Download
		want string // a part of the one problem, or "" for none
	}{
		{"one file for all", Download{Version: "1.2.3", Files: map[string]File{Any: file("https://example.com/1.2.3/a.sh")}}, ""},
		{"both architectures", Download{Version: "v1", Files: map[string]File{
			"linux/amd64": file("https://example.com/v1/a-amd64.tgz"), "linux/arm64": file("https://example.com/v1/a-arm64.tgz")}}, ""},
		{"one architecture, declared", Download{Version: "v1", Arch: []string{"amd64"}, Files: map[string]File{
			"linux/amd64": file("https://example.com/v1/a.deb")}}, ""},
		{"a commit", Download{Version: "1df8e3f87f3a84ebc3ec2ebde1e17fcd44909b68", Files: map[string]File{Any: file("https://example.com/1df8e3f/install.sh")}}, ""},
		{"no version", Download{Files: map[string]File{Any: file("https://example.com/a.sh")}}, "no version"},
		{"latest", Download{Version: "latest", Files: map[string]File{Any: file("https://example.com/a.sh")}}, "not fixed"},
		{"a branch in the address", Download{Version: "1", Files: map[string]File{Any: file("https://example.com/raw/master/a.sh")}}, "follows a branch"},
		{"the newest release in the address", Download{Version: "1", Files: map[string]File{Any: file("https://example.com/releases/latest/download/a.tgz")}}, "follows a branch"},
		{"a missing pair", Download{Version: "v1", Files: map[string]File{"linux/amd64": file("https://example.com/v1/a.deb")}}, "no file for linux/arm64"},
		{"plain http", Download{Version: "v1", Files: map[string]File{Any: file("http://example.com/v1/a.sh")}}, "https"},
		{"no hash", Download{Version: "v1", Files: map[string]File{Any: {URL: "https://example.com/v1/a.sh"}}}, "sha256"},
		{"an upper case hash", Download{Version: "v1", Files: map[string]File{Any: {URL: "https://example.com/v1/a.sh", SHA256: strings.ToUpper(h)}}}, "sha256"},
		{"an unknown key", Download{Version: "v1", Files: map[string]File{"windows/amd64": file("https://example.com/v1/a.exe")}}, "not <system>/<architecture>"},
		{"any with a pair", Download{Version: "v1", Arch: []string{"amd64"}, Files: map[string]File{
			Any: file("https://example.com/v1/a"), "linux/amd64": file("https://example.com/v1/b")}}, "stands alone"},
		{"no file", Download{Version: "v1"}, "no file"},
		{"a name that leaves the folder", Download{Version: "v1", Files: map[string]File{Any: {URL: "https://example.com/v1/a", SHA256: h, Name: "../a"}}}, "plain name"},
	}
	for _, c := range cases {
		got := c.d.Problems("tool")
		switch {
		case c.want == "" && len(got) != 0:
			t.Errorf("%s: problems %v, want none", c.name, got)
		case c.want != "" && (len(got) != 1 || !strings.Contains(got[0], c.want)):
			t.Errorf("%s: problems %v, want one with %q", c.name, got, c.want)
		}
	}
}

func TestForAndLoad(t *testing.T) {
	dir := t.TempDir()
	if s, err := Load(filepath.Join(dir, FileName)); err != nil || len(s.Downloads) != 0 {
		t.Fatalf("a missing file: %v %v", s, err)
	}
	file := filepath.Join(dir, FileName)
	text := `{"downloads": {"b": {"version": "1", "files": {"any": {"url": "https://example.com/1/b", "sha256": "` + sum("b") + `"}}},
	"a": {"version": "2", "files": {"linux/amd64": {"url": "https://example.com/2/a", "sha256": "` + sum("a") + `"}}}}}`
	if err := os.WriteFile(file, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
	s, err := Load(file)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(s.IDs(), " "); got != "a b" {
		t.Fatalf("ids = %q", got)
	}
	if _, ok := s.Downloads["a"].For("linux", "arm64"); ok {
		t.Fatal("a file was found for a pair that has none")
	}
	if f, ok := s.Downloads["a"].For("linux", "amd64"); !ok || f.SaveName() != "a" {
		t.Fatalf("linux/amd64: %v %v", f, ok)
	}
	if _, ok := s.Downloads["b"].For("macos", "arm64"); !ok {
		t.Fatal("the file for all was not found")
	}
	if err := os.WriteFile(file, []byte(`{"downloads": {}, "other": 1}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := Load(file); err == nil {
		t.Fatal("an unknown field was accepted")
	}
}

func TestAHoldNeedsAVersionAndAReason(t *testing.T) {
	file := filepath.Join(t.TempDir(), FileName)
	text := `{"downloads": {"tool": {"version": "1.0.0", "hold": {"version": "2.0.0", "reason": "another publisher"},
		"files": {"any": {"url": "https://github.com/o/r/releases/download/v1.0.0/tool", "sha256": "` + strings.Repeat("a", 64) + `"}}}}}`
	if err := os.WriteFile(file, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	set, err := Load(file)
	if err != nil {
		t.Fatalf("a pin with a hold is not read: %v", err)
	}
	d := set.Downloads["tool"]
	if p := d.Problems("tool"); len(p) != 0 {
		t.Errorf("a full hold has problems: %v", p)
	}
	d.Hold = &Hold{Version: "2.0.0"}
	if p := d.Problems("tool"); len(p) != 1 || !strings.Contains(p[0], "a hold needs") {
		t.Errorf("a hold without a reason: %v", p)
	}
}
