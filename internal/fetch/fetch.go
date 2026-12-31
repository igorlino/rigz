// Package fetch downloads the files that a module pins: each one has a version,
// an address and a SHA-256, and a file that does not match its hash is never
// handed to a script (docs/security.md, "Downloads").
package fetch

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

// FileName is the file of a module that lists its downloads, in its data folder.
const FileName = "downloads.json"

// Any is the key of a file that is the same on every system and architecture.
const Any = "any"

// File is one file to download.
type File struct {
	URL    string `json:"url"`
	SHA256 string `json:"sha256"`
	// Size in bytes. Optional; when it is there, a download of another size stops early.
	Size int64 `json:"size,omitempty"`
	// Name is the name of the saved file. Without it, the last part of the address.
	Name string `json:"name,omitempty"`
}

// Download is one pinned download: a version, and one file for each system and
// architecture, or one file for all of them.
type Download struct {
	Version string `json:"version"`
	// Arch names the architectures that the download exists for, when it does
	// not exist for all. Without it, a system needs a file for each of Arches.
	Arch []string `json:"arch,omitempty"`
	// Files maps "<system>/<architecture>", or "any", to a file.
	Files map[string]File `json:"files"`
	// Hold names a newer version that a person judged and did not take. Nothing
	// that installs reads it: scripts/module-pins.py lists the pin as held, not
	// as behind, until a version newer than that one comes.
	Hold *Hold `json:"hold,omitempty"`
}

// Hold is a version of a download that is not taken, and why.
type Hold struct {
	Version string `json:"version"`
	Reason  string `json:"reason"`
}

// Set is the content of a downloads.json.
type Set struct {
	Downloads map[string]Download `json:"downloads"`
}

// Systems and Arches are the names that a key of Files is built from.
var (
	Systems = []string{"macos", "linux"}
	Arches  = []string{"arm64", "amd64"}
)

var (
	hashPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)
	idPattern   = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
	namePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9 ._+-]*$`)
	// moving names a part of an address that follows a branch or the newest release.
	moving = regexp.MustCompile(`(^|/)(latest|HEAD|master|main|refs/heads)(/|$)`)
)

// Load reads the downloads of a module. A module without the file has none.
func Load(file string) (Set, error) {
	var s Set
	data, err := os.ReadFile(file)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return s, err
	}
	dec := json.NewDecoder(strings.NewReader(string(data)))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&s); err != nil {
		return s, fmt.Errorf("%s: %w", file, err)
	}
	return s, nil
}

// IDs lists the downloads by id.
func (s Set) IDs() []string {
	ids := make([]string, 0, len(s.Downloads))
	for id := range s.Downloads {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	return ids
}

// For gives the file of a system and an architecture: the one of the pair, or
// the one for all.
func (d Download) For(system, arch string) (File, bool) {
	if f, ok := d.Files[system+"/"+arch]; ok {
		return f, true
	}
	f, ok := d.Files[Any]
	return f, ok
}

// SaveName is the name that the file is saved under.
func (f File) SaveName() string {
	if f.Name != "" {
		return f.Name
	}
	u, err := url.Parse(f.URL)
	if err != nil {
		return ""
	}
	name, err := url.PathUnescape(path.Base(u.Path))
	if err != nil {
		return ""
	}
	return name
}

// Problems lists what is wrong with the download, one line each. A download
// that passes has a fixed version, and for every system that it names a file
// with a hash for each architecture.
func (d Download) Problems(id string) []string {
	var out []string
	bad := func(format string, a ...any) { out = append(out, id+": "+fmt.Sprintf(format, a...)) }
	if !idPattern.MatchString(id) {
		bad("the id must match %s", idPattern)
	}
	switch {
	case d.Version == "":
		bad("no version")
	case moving.MatchString(d.Version):
		bad("the version %q is not fixed: name a release or a full commit", d.Version)
	}
	arches := Arches
	if len(d.Arch) > 0 {
		arches = d.Arch
		for _, a := range d.Arch {
			if !contains(Arches, a) {
				bad("unknown architecture %q in arch", a)
			}
		}
	}
	if len(d.Files) == 0 {
		bad("no file")
	}
	if d.Hold != nil && (strings.TrimSpace(d.Hold.Version) == "" || strings.TrimSpace(d.Hold.Reason) == "") {
		bad("a hold needs the version that is not taken, and a reason")
	}
	keys := make([]string, 0, len(d.Files))
	for key := range d.Files {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	named := map[string]bool{}
	for _, key := range keys {
		f := d.Files[key]
		if key != Any {
			system, arch, ok := strings.Cut(key, "/")
			if !ok || !contains(Systems, system) || !contains(Arches, arch) {
				bad("the key %q is not <system>/<architecture> or %q", key, Any)
				continue
			}
			if !contains(arches, arch) {
				bad("the key %q names an architecture that arch leaves out", key)
			}
			named[system] = true
		} else if len(d.Files) > 1 {
			bad("%q stands alone: a download has one file for all, or one for each pair", Any)
		}
		out = append(out, f.problems(id+" "+key)...)
	}
	systems := make([]string, 0, len(named))
	for system := range named {
		systems = append(systems, system)
	}
	sort.Strings(systems)
	for _, system := range systems {
		for _, arch := range arches {
			if _, ok := d.Files[system+"/"+arch]; !ok {
				bad("no file for %s/%s: add it, or name the architectures in arch", system, arch)
			}
		}
	}
	return out
}

func (f File) problems(where string) []string {
	var out []string
	bad := func(format string, a ...any) { out = append(out, where+": "+fmt.Sprintf(format, a...)) }
	u, err := url.Parse(f.URL)
	switch {
	case f.URL == "":
		bad("no address")
	case err != nil || u.Scheme != "https" || u.Host == "":
		bad("the address must be an https address")
	case moving.MatchString(strings.Trim(u.Path, "/")):
		bad("the address follows a branch or the newest release: %s", f.URL)
	}
	if !hashPattern.MatchString(f.SHA256) {
		bad("sha256 must be 64 lowercase hex digits")
	}
	if f.Size < 0 {
		bad("size must not be negative")
	}
	if name := f.SaveName(); !namePattern.MatchString(name) {
		bad("the file name %q is not a plain name: give one in name", name)
	}
	return out
}

// Problems lists what is wrong with every download of the set, by id.
func (s Set) Problems() []string {
	var out []string
	for _, id := range s.IDs() {
		out = append(out, s.Downloads[id].Problems(id)...)
	}
	return out
}

func contains(list []string, s string) bool {
	for _, v := range list {
		if v == s {
			return true
		}
	}
	return false
}

// Client is what Get needs of an HTTP client.
type Client interface {
	Do(req *http.Request) (*http.Response, error)
}

// NewClient is the client of rigz: it follows a redirect only to an https address.
func NewClient() *http.Client {
	return &http.Client{
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if req.URL.Scheme != "https" {
				return fmt.Errorf("redirect to an address that is not https: %s", req.URL)
			}
			if len(via) >= 10 {
				return errors.New("stopped after 10 redirects")
			}
			return nil
		},
	}
}

// ErrMismatch means that a downloaded file does not have the pinned hash.
var ErrMismatch = errors.New("the file does not match its pinned sha256")

// Get returns the path of the file in the cache, and downloads it first when it
// is not there. The path is cache/downloads/<sha256>/<name>, so two versions of
// one file never share a place. A file whose hash differs is deleted.
func Get(ctx context.Context, client Client, cache string, f File) (string, error) {
	if !hashPattern.MatchString(f.SHA256) {
		return "", errors.New("the download has no valid sha256")
	}
	name := f.SaveName()
	if !namePattern.MatchString(name) {
		return "", fmt.Errorf("the file name %q is not a plain name", name)
	}
	dir := filepath.Join(cache, "downloads", f.SHA256)
	dest := filepath.Join(dir, name)
	if sum, err := Sum(dest); err == nil {
		if sum == f.SHA256 {
			return dest, nil
		}
		// A cached file that changed on disk is not trusted.
		if err := os.Remove(dest); err != nil {
			return "", err
		}
	}
	u, err := url.Parse(f.URL)
	if err != nil || u.Scheme != "https" {
		return "", fmt.Errorf("the address must be an https address: %s", f.URL)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, f.URL, nil)
	if err != nil {
		return "", err
	}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("%s: %s", f.URL, resp.Status)
	}
	tmp, err := os.CreateTemp(dir, ".part-*")
	if err != nil {
		return "", err
	}
	defer os.Remove(tmp.Name())
	hash := sha256.New()
	body := io.Reader(resp.Body)
	if f.Size > 0 {
		// One byte more than expected is enough to know that the size is wrong.
		body = io.LimitReader(body, f.Size+1)
	}
	n, err := io.Copy(io.MultiWriter(tmp, hash), body)
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return "", fmt.Errorf("%s: %w", f.URL, err)
	}
	if f.Size > 0 && n != f.Size {
		return "", fmt.Errorf("%w: %s has another size than the pinned %d bytes", ErrMismatch, f.URL, f.Size)
	}
	if got := hex.EncodeToString(hash.Sum(nil)); got != f.SHA256 {
		return "", fmt.Errorf("%w: %s\n  pinned: %s\n  got:    %s", ErrMismatch, f.URL, f.SHA256, got)
	}
	if err := os.Chmod(tmp.Name(), 0o644); err != nil {
		return "", err
	}
	if err := os.Rename(tmp.Name(), dest); err != nil {
		return "", err
	}
	return dest, nil
}

// Sum is the SHA-256 of a file, in lowercase hex.
func Sum(file string) (string, error) {
	in, err := os.Open(file)
	if err != nil {
		return "", err
	}
	defer in.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, in); err != nil {
		return "", err
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}
