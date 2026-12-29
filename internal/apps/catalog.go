// Package apps is the app catalog of the apps module: the desktop apps of a
// system, where each one comes from, and what is retired. It reads the catalog,
// checks it, and selects the apps that a command works on. The programs that
// install an app (brew, mas, winget, dpkg) are driven by the backend script of
// the module; this package decides what the backend is asked to do.
package apps

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"

	"github.com/igorlino/rigz/internal/datalist"
	"github.com/igorlino/rigz/internal/fetch"
)

// Source is one way to install an app: a package provider.
type Source struct {
	Name string
	// System is the system that the provider exists on.
	System string
	// Label says what the provider installs, for a heading.
	Label string
	// Package is the pattern that a package id must match. An id goes into the
	// argument list of a package manager, so it is never free text.
	Package *regexp.Regexp
	// Hint is an example of a valid id, for the message.
	Hint string
	// Download is true when the provider installs a file that the catalog pins.
	Download bool
	// BundleSuffix is what the bundle name must end with, or "".
	BundleSuffix string
}

// Sources are the providers, by system and then in the order of the help.
var Sources = []Source{
	{Name: "cask", System: "macos", Label: "macOS apps", Package: regexp.MustCompile(`^[a-z0-9][a-z0-9@._+-]*(/[a-z0-9][a-z0-9@._+-]*){0,2}$`), Hint: "a cask name such as ghostty", BundleSuffix: ".app"},
	{Name: "dmg", System: "macos", Label: "macOS apps", Package: regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)?$`), Hint: "the project, such as peazip/PeaZip", Download: true, BundleSuffix: ".app"},
	{Name: "mas", System: "macos", Label: "macOS apps", Package: regexp.MustCompile(`^[0-9]+$`), Hint: "a numeric App Store id", BundleSuffix: ".app"},
	{Name: "winget", System: "linux", Label: "Windows apps (winget.exe)", Package: regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9+_-]*(\.[A-Za-z0-9+_-]+)*$`), Hint: "a winget id such as Microsoft.PowerToys", BundleSuffix: ".exe"},
	{Name: "deb", System: "linux", Label: "WSLg apps (.deb)", Package: regexp.MustCompile(`^[a-z0-9][a-z0-9.+-]*$`), Hint: "the name of the Debian package", Download: true},
}

// SourcesOf lists the providers of a system.
func SourcesOf(system string) []Source {
	var out []Source
	for _, s := range Sources {
		if s.System == system {
			out = append(out, s)
		}
	}
	return out
}

// SourceNames lists the names of the providers of a system.
func SourceNames(system string) []string {
	var out []string
	for _, s := range SourcesOf(system) {
		out = append(out, s.Name)
	}
	return out
}

func sourceOf(system, name string) (Source, bool) {
	for _, s := range SourcesOf(system) {
		if s.Name == name {
			return s, true
		}
	}
	return Source{}, false
}

// Tiers are the two tiers of the catalog: the apps that a setup installs, and the rest.
var Tiers = []string{"core", "optional"}

// Phases are the moments at which an app can run a hook of its own.
var Phases = []string{"install", "uninstall", "check"}

// DefaultHandler makes an app the default app for file types (macOS).
type DefaultHandler struct {
	BundleID string   `json:"bundle_id"`
	UTIs     []string `json:"utis"`
	// Extensions is for the reader; only the UTIs are set.
	Extensions []string `json:"extensions,omitempty"`
}

// App is one entry of the catalog.
type App struct {
	Key         string `json:"key"`
	Source      string `json:"source"`
	Package     string `json:"package"`
	Bundle      string `json:"bundle"`
	Category    string `json:"category"`
	Recommended *bool  `json:"recommended"`
	Description string `json:"description"`
	// Process is the Windows image name, when it is not the bundle (winget).
	Process        string            `json:"process,omitempty"`
	Hooks          map[string]string `json:"hooks,omitempty"`
	DefaultHandler *DefaultHandler   `json:"default_handler,omitempty"`
	// Download pins the file that the provider installs (dmg, deb).
	Download *fetch.Download `json:"download,omitempty"`
	// Overlay is the name of the overlay that adds or changes the entry.
	Overlay string `json:"-"`
}

// Tier is "core" for an app that a setup installs, and "optional" for the rest.
func (a App) Tier() string {
	if a.Recommended != nil && *a.Recommended {
		return "core"
	}
	return "optional"
}

// Retired is an app that the catalog no longer installs.
type Retired struct {
	Key        string `json:"key"`
	Source     string `json:"source"`
	Package    string `json:"package"`
	Bundle     string `json:"bundle"`
	ReplacedBy string `json:"replaced_by"`
	Reason     string `json:"reason"`
}

// Catalog is the catalog of one system.
type Catalog struct {
	System  string
	Apps    []App
	Retired []Retired
	// own are the entries of rigz itself, before an overlay adds, changes or
	// leaves out one. The Brewfile of rigz is about these only.
	own []App
	// Paths of the three files, for the messages.
	AppsFile, RetiredFile, Brewfile string
	// Notes are what a person should know about the files of the overlays and
	// what stops nothing: a key to leave out that the catalog does not have,
	// and an app of rigz that changed since an overlay put its own in its place.
	Notes []string
}

// Paths are the files of the catalog. A test, or a person who tries a change,
// replaces one through the environment.
type Paths struct {
	Apps, Retired, Brewfile, Manifest string
	// Extra are the files with which the overlays change the catalog, in the
	// order of their loading.
	Extra []Extra
	// Seen remembers the apps of rigz that an overlay put its own in the place
	// of; nil when nobody keeps the record.
	Seen datalist.Seen
}

// Extra is the file of one overlay module for the catalog:
// data/apps.<system>.json, with "apps" (entries to add, or to put in the place
// of an entry with the same key) and "skip" (keys to leave out).
type Extra struct {
	// Overlay is the name of the overlay, and File the path.
	Overlay, File string
}

// extraFile is the content of such a file.
type extraFile struct {
	Apps []App    `json:"apps"`
	Skip []string `json:"skip"`
}

// brewApps are the entries that the Brewfile of rigz is made from.
func (c *Catalog) brewApps() []App {
	if c.own != nil {
		return c.own
	}
	return c.Apps
}

// merge applies the file of one overlay.
func (c *Catalog) merge(x Extra, seen datalist.Seen) error {
	data, err := os.ReadFile(x.File)
	if err != nil {
		return err
	}
	var f extraFile
	if err := strict(data, &f); err != nil {
		return fmt.Errorf("%s is not {\"apps\": [...], \"skip\": [...]}: %w", x.File, err)
	}
	for _, key := range f.Skip {
		before := len(c.Apps)
		c.Apps = slices.DeleteFunc(c.Apps, func(a App) bool { return a.Key == key })
		if len(c.Apps) == before {
			// Not a fault: a later version of the catalog can retire an app that
			// an overlay left out, and the rest of its file must still count.
			c.Notes = append(c.Notes, fmt.Sprintf("%s: \"skip\" names %q, which is not an app of the catalog; take it out of the file", x.File, key))
		}
	}
	// An entry of an overlay is checked before any command uses it: its
	// package id becomes an argument of a package manager.
	if problems := CheckExtra(x.File, c.System); len(problems) > 0 {
		return fmt.Errorf("%s: %s", x.File, strings.Join(problems, "; "))
	}
	for _, a := range f.Apps {
		mine, _ := json.Marshal(a)
		a.Overlay = x.Overlay
		if i := slices.IndexFunc(c.Apps, func(have App) bool { return have.Key == a.Key }); i >= 0 {
			if c.Apps[i].Overlay == "" {
				base, _ := json.Marshal(c.Apps[i])
				if seen.Stale(x.Overlay, a.Key, base, mine) {
					c.Notes = append(c.Notes, datalist.StaleNote(x.File, a.Key))
				}
			}
			c.Apps[i] = a
			continue
		}
		c.Apps = append(c.Apps, a)
	}
	return nil
}

// DefaultPaths are the files of the apps module below a root, with the
// overrides of the environment.
func DefaultPaths(root, system string, getenv func(string) string) Paths {
	data := filepath.Join(root, "modules", "apps", "data")
	pick := func(name, fallback string) string {
		if v := getenv(name); v != "" {
			return v
		}
		return fallback
	}
	return Paths{
		Apps:     pick("APPS_JSON_PATH", filepath.Join(data, "apps."+system+".json")),
		Retired:  pick("APPS_RETIRED_JSON_PATH", filepath.Join(data, "apps-retired."+system+".json")),
		Brewfile: pick("BREWFILE_PATH", filepath.Join(data, "Brewfile."+system)),
		Manifest: pick("COMMANDS_JSON_PATH", filepath.Join(root, "modules", "apps", "module.json")),
	}
}

// Load reads the catalog. It fails when the app file is missing or is not a
// list with at least one app; a missing list of retired apps is an empty one.
// What is wrong inside an entry is left to Problems.
func Load(p Paths, system string) (*Catalog, error) {
	c := &Catalog{System: system, AppsFile: p.Apps, RetiredFile: p.Retired, Brewfile: p.Brewfile}
	data, err := os.ReadFile(p.Apps)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, fmt.Errorf("app catalog not found: %s", p.Apps)
	}
	if err != nil {
		return nil, err
	}
	if err := strict(data, &c.Apps); err != nil {
		return nil, fmt.Errorf("%s is not a list of apps: %w", p.Apps, err)
	}
	if len(c.Apps) == 0 {
		return nil, fmt.Errorf("%s is not a list with at least one app", p.Apps)
	}
	data, err = os.ReadFile(p.Retired)
	switch {
	case errors.Is(err, fs.ErrNotExist):
	case err != nil:
		return nil, err
	default:
		if err := strict(data, &c.Retired); err != nil {
			return nil, fmt.Errorf("%s is not a list of retired apps: %w", p.Retired, err)
		}
	}
	if len(p.Extra) > 0 {
		c.own = slices.Clone(c.Apps)
		for _, x := range p.Extra {
			if err := c.merge(x, p.Seen); err != nil {
				return nil, err
			}
		}
	}
	return c, nil
}

// strict decodes JSON and refuses a field that the catalog does not know, so a
// misspelled field is an error and not a silent default.
func strict(data []byte, into any) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	return dec.Decode(into)
}

// Find gives the app with the key.
func (c *Catalog) Find(key string) (App, bool) {
	for _, a := range c.Apps {
		if a.Key == key {
			return a, true
		}
	}
	return App{}, false
}

// Keys lists the keys of the apps, sorted.
func (c *Catalog) Keys() []string {
	out := make([]string, 0, len(c.Apps))
	for _, a := range c.Apps {
		out = append(out, a.Key)
	}
	sort.Strings(out)
	return out
}

// Categories lists the categories that the catalog uses, sorted.
func (c *Catalog) Categories() []string {
	seen := map[string]bool{}
	var out []string
	for _, a := range c.Apps {
		if a.Category != "" && !seen[a.Category] {
			seen[a.Category] = true
			out = append(out, a.Category)
		}
	}
	sort.Strings(out)
	return out
}

// Filter narrows the catalog to the apps that a command names.
type Filter struct {
	Category, Tier, Source, Key string
	// All also takes the optional apps, where a command would take the core ones.
	All bool
}

// Narrow is true when the filter names a category, a tier or a key: the person
// then asked for exactly these apps, optional ones included.
func (f Filter) Narrow() bool {
	return f.Category != "" || f.Tier != "" || f.Key != ""
}

// Check refuses a value that the catalog does not have.
func (c *Catalog) Check(f Filter) error {
	if f.Category != "" && !contains(c.Categories(), f.Category) {
		return fmt.Errorf("unknown category %q (expected: %s)", f.Category, strings.Join(c.Categories(), "|"))
	}
	if f.Tier != "" && !contains(Tiers, f.Tier) {
		return fmt.Errorf("unknown tier %q (expected: %s)", f.Tier, strings.Join(Tiers, "|"))
	}
	if names := SourceNames(c.System); f.Source != "" && !contains(names, f.Source) {
		return fmt.Errorf("unknown source %q (expected: %s)", f.Source, strings.Join(names, "|"))
	}
	return nil
}

// Match lists the apps that pass the filter, in the order of the catalog.
func (c *Catalog) Match(f Filter) []App {
	var out []App
	for _, a := range c.Apps {
		if (f.Category == "" || a.Category == f.Category) &&
			(f.Tier == "" || a.Tier() == f.Tier) &&
			(f.Source == "" || a.Source == f.Source) &&
			(f.Key == "" || a.Key == f.Key) {
			out = append(out, a)
		}
	}
	return out
}

// Required is true for an app that a check wants installed and an install
// installs: a core app, or any app that the filter asked for.
func (f Filter) Required(a App) bool {
	return a.Tier() == "core" || f.All || f.Narrow()
}

func contains(list []string, s string) bool {
	for _, v := range list {
		if v == s {
			return true
		}
	}
	return false
}

// CheckExtra lists what is wrong with the file of an overlay module for the
// catalog of a system, one line each.
func CheckExtra(file, system string) []string {
	data, err := os.ReadFile(file)
	if err != nil {
		return []string{err.Error()}
	}
	var f extraFile
	if err := strict(data, &f); err != nil {
		return []string{fmt.Sprintf("not {\"apps\": [...], \"skip\": [...]}: %v", err)}
	}
	if len(SourcesOf(system)) == 0 {
		return []string{fmt.Sprintf("%q is not a system", system)}
	}
	c := &Catalog{System: system, Apps: f.Apps}
	out := c.Problems()
	for _, key := range f.Skip {
		if !keyPattern.MatchString(key) {
			out = append(out, fmt.Sprintf("skip: %q is not a key", key))
		}
	}
	return out
}
