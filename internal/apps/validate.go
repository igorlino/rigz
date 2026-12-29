package apps

import (
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"sort"
	"strings"
)

var (
	keyPattern    = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
	hookPattern   = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
	bundlePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9 ._+-]*$`)
	// A bundle id and a UTI go into the argument list of duti.
	dottedPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)
)

// Problems lists what is wrong with the entries of the catalog, one line each.
func (c *Catalog) Problems() []string {
	var out []string
	seen := map[string]int{}
	for i, a := range c.Apps {
		name := a.Key
		if name == "" {
			name = "?"
		}
		where := fmt.Sprintf("entry %d (%s)", i, name)
		for _, p := range a.problems(c.System) {
			out = append(out, where+": "+p)
		}
		seen[a.Key]++
	}
	for _, key := range c.Keys() {
		if key != "" && seen[key] > 1 {
			out = append(out, "duplicate key: "+key)
			seen[key] = 0
		}
	}
	for _, r := range c.Retired {
		name := r.Key
		if name == "" {
			name = "?"
		}
		for _, p := range r.problems(c) {
			out = append(out, "retired "+name+": "+p)
		}
	}
	return out
}

func (a App) problems(system string) []string {
	var out []string
	bad := func(format string, args ...any) { out = append(out, fmt.Sprintf(format, args...)) }
	for _, f := range []struct{ name, value string }{
		{"key", a.Key}, {"source", a.Source}, {"package", a.Package},
		{"bundle", a.Bundle}, {"category", a.Category}, {"description", a.Description},
	} {
		if f.value == "" {
			bad("missing or empty field %s", f.name)
		}
	}
	if a.Key != "" && !keyPattern.MatchString(a.Key) {
		bad("key must match %s", keyPattern)
	}
	if a.Recommended == nil {
		bad("recommended must be true or false")
	}
	if a.Bundle != "" && !bundlePattern.MatchString(a.Bundle) {
		bad("bundle must be a plain file name")
	}
	src, known := sourceOf(system, a.Source)
	if a.Source != "" && !known {
		bad("unknown source %s (%s)", a.Source, strings.Join(SourceNames(system), "|"))
	}
	if known {
		if a.Package != "" && !src.Package.MatchString(a.Package) {
			bad("%s package must be %s", src.Name, src.Hint)
		}
		if src.BundleSuffix != "" && a.Bundle != "" && !strings.HasSuffix(a.Bundle, src.BundleSuffix) {
			bad("bundle must end with %s", src.BundleSuffix)
		}
		if src.Name == "deb" && strings.HasSuffix(a.Bundle, ".exe") {
			bad("deb bundle must not end with .exe")
		}
		switch {
		case src.Download && a.Download == nil:
			bad("%s apps need download: a version, and an address and a sha256 for each architecture", src.Name)
		case !src.Download && a.Download != nil:
			bad("download is only for the sources that install a pinned file, not for %s", src.Name)
		case src.Download:
			for _, p := range a.Download.Problems("download") {
				out = append(out, p)
			}
			for key := range a.Download.Files {
				if !strings.HasPrefix(key, system+"/") {
					bad("download: the file %q is not for %s", key, system)
				}
			}
		}
	}
	if a.Process != "" {
		if !strings.HasSuffix(a.Process, ".exe") || !bundlePattern.MatchString(a.Process) {
			bad("process must be a Windows image name ending with .exe")
		}
		if a.Source != "winget" {
			bad("process is only used for winget apps")
		}
	}
	if d := a.DefaultHandler; d != nil {
		if system != "macos" {
			bad("default_handler is only used on macos")
		}
		if !dottedPattern.MatchString(d.BundleID) {
			bad("default_handler.bundle_id missing or not a bundle id")
		}
		if len(d.UTIs) == 0 {
			bad("default_handler.utis must be a non-empty array of strings")
		}
		for _, u := range d.UTIs {
			if !dottedPattern.MatchString(u) {
				bad("default_handler.utis: %q is not a type identifier", u)
			}
		}
	}
	phases := make([]string, 0, len(a.Hooks))
	for phase := range a.Hooks {
		phases = append(phases, phase)
	}
	sort.Strings(phases)
	for _, phase := range phases {
		if !contains(Phases, phase) || !hookPattern.MatchString(a.Hooks[phase]) {
			bad("hooks must map %s to a hook id (got %s)", strings.Join(Phases, "|"), phase)
		}
	}
	return out
}

func (r Retired) problems(c *Catalog) []string {
	var out []string
	bad := func(format string, args ...any) { out = append(out, fmt.Sprintf(format, args...)) }
	for _, f := range []struct{ name, value string }{
		{"key", r.Key}, {"source", r.Source}, {"package", r.Package},
		{"bundle", r.Bundle}, {"replaced_by", r.ReplacedBy}, {"reason", r.Reason},
	} {
		if f.value == "" {
			bad("missing or empty field %s", f.name)
		}
	}
	src, known := sourceOf(c.System, r.Source)
	if r.Source != "" && !known {
		bad("unknown source %s (%s)", r.Source, strings.Join(SourceNames(c.System), "|"))
	}
	if known {
		if r.Package != "" && !src.Package.MatchString(r.Package) {
			bad("%s package must be %s", src.Name, src.Hint)
		}
		if src.BundleSuffix != "" && r.Bundle != "" && !strings.HasSuffix(r.Bundle, src.BundleSuffix) {
			bad("bundle must end with %s", src.BundleSuffix)
		}
	}
	if r.Bundle != "" && !bundlePattern.MatchString(r.Bundle) {
		bad("bundle must be a plain file name")
	}
	if r.ReplacedBy != "" {
		if _, ok := c.Find(r.ReplacedBy); !ok {
			bad("replaced_by %s is not a key in %s", r.ReplacedBy, c.AppsFile)
		}
	}
	if _, ok := c.Find(r.Key); ok && r.Key != "" {
		bad("still listed in %s", c.AppsFile)
	}
	return out
}

// HookRefs lists every hook that the catalog names, as "<key> <phase> <id>".
func (c *Catalog) HookRefs() [][3]string {
	var out [][3]string
	for _, a := range c.Apps {
		for _, phase := range Phases {
			if id := a.Hooks[phase]; id != "" {
				out = append(out, [3]string{a.Key, phase, id})
			}
		}
	}
	return out
}

// ManifestProblems compares the values that the manifest of the module offers
// for the flags of its commands (completion and help read them) with the
// catalog. A manifest that is not there is not checked.
func (c *Catalog) ManifestProblems(manifest string) ([]string, error) {
	if c.own != nil {
		// The manifest of rigz offers the apps of rigz; an overlay does not change it.
		core := *c
		core.Apps, core.own = c.own, nil
		return core.ManifestProblems(manifest)
	}
	data, err := os.ReadFile(manifest)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	type arg struct {
		Name   string   `json:"name"`
		Values []string `json:"values"`
	}
	type entry struct {
		Args []arg `json:"args"`
	}
	var doc struct {
		Groups map[string]struct {
			Commands map[string]struct {
				entry
				Systems map[string]entry `json:"systems"`
			} `json:"commands"`
		} `json:"groups"`
	}
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, fmt.Errorf("%s: %w", manifest, err)
	}
	values := func(command, flag string) string {
		cmd := doc.Groups["apps"].Commands[command]
		e := cmd.entry
		if s, ok := cmd.Systems[c.System]; ok {
			e = s
		}
		for _, a := range e.Args {
			if strings.HasPrefix(a.Name, flag+",") || a.Name == flag {
				v := append([]string(nil), a.Values...)
				sort.Strings(v)
				return strings.Join(v, "|")
			}
		}
		return ""
	}
	var out []string
	checks := []struct {
		flag, want, what string
		commands         []string
	}{
		{"-C", strings.Join(c.Categories(), "|"), "the categories of the catalog", []string{"list", "check", "install", "uninstall"}},
		{"-t", strings.Join(Tiers, "|"), "the tiers", []string{"list", "check", "install"}},
		{"-s", strings.Join(sorted(SourceNames(c.System)), "|"), "the sources of this system", []string{"list", "check", "install", "uninstall"}},
		{"-k", strings.Join(c.Keys(), "|"), "the keys of the catalog", []string{"check", "install", "uninstall"}},
	}
	for _, ch := range checks {
		for _, command := range ch.commands {
			if have := values(command, ch.flag); have != ch.want {
				if ch.flag == "-k" {
					out = append(out, fmt.Sprintf("module.json apps %s -k values differ from %s", command, ch.what))
					continue
				}
				out = append(out, fmt.Sprintf("module.json apps %s %s values (%s) differ from %s (%s)", command, ch.flag, have, ch.what, ch.want))
			}
		}
	}
	return out, nil
}

func sorted(list []string) []string {
	out := append([]string(nil), list...)
	sort.Strings(out)
	return out
}
