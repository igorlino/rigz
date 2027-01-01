package module

import (
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"

	"github.com/igorlino/rigz/internal/apps"
	"github.com/igorlino/rigz/internal/datalist"
	"github.com/igorlino/rigz/internal/fetch"
	"github.com/igorlino/rigz/internal/platform"
	"github.com/igorlino/rigz/internal/registry"
)

// ManifestKeys are the top-level keys of a module.json
// (schema/module.schema.json; a test compares the two).
var ManifestKeys = []string{"$schema", "cli", "dryRun", "extends", "groups", "host", "id", "lists", "name", "os", "provides", "requires", "sudoHooks", "tiers", "timeout", "uses"}

// coreKeys are the keys that only the core module of rigz uses: they are
// about rigz as a whole.
var coreKeys = []string{"name", "tiers"}

var (
	checkID  = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)
	longFlag = regexp.MustCompile(`--[a-z][a-z0-9-]*`)
)

// checked is the part of a manifest that Verify reads.
type checked struct {
	ID       string   `json:"id"`
	CLI      string   `json:"cli"`
	OS       []string `json:"os"`
	Host     []string `json:"host"`
	Requires []string `json:"requires"`
	Uses     []string `json:"uses"`
	Extends  []string `json:"extends"`
	Provides []string `json:"provides"`
	Groups   map[string]struct {
		Commands map[string]struct {
			Host    []string       `json:"host"`
			Builtin bool           `json:"builtin"`
			Args    []registry.Arg `json:"args"`
			Systems map[string]struct {
				Args []registry.Arg `json:"args"`
			} `json:"systems"`
		} `json:"commands"`
	} `json:"groups"`
}

// Verify lists what is wrong with the module in the folder, one line each, by
// reading its files. It runs nothing. overlay is true for a module that is not
// part of rigz. docs/design.md, "Validation", names the rules; the lint of the
// shell code is a separate step of "rigz module check".
func Verify(dir string, overlay bool) []string {
	var out []string
	bad := func(format string, args ...any) { out = append(out, fmt.Sprintf(format, args...)) }
	data, err := os.ReadFile(filepath.Join(dir, registry.ManifestName))
	if err != nil {
		return []string{err.Error()}
	}
	var top map[string]json.RawMessage
	var m checked
	if err := json.Unmarshal(data, &top); err != nil {
		return []string{registry.ManifestName + ": " + err.Error()}
	}
	if err := json.Unmarshal(data, &m); err != nil {
		return []string{registry.ManifestName + ": " + err.Error()}
	}
	for key := range top {
		switch {
		case !slices.Contains(ManifestKeys, key):
			bad("%s: %q is not a key of a manifest", registry.ManifestName, key)
		case overlay && slices.Contains(coreKeys, key):
			bad("%s: %q is for the core module of rigz", registry.ManifestName, key)
		}
	}
	if overlay && m.CLI != "" {
		if err := registry.ValidCommandName(m.CLI); err != nil {
			bad("cli: %v", err)
		}
	}
	switch {
	case !checkID.MatchString(m.ID):
		bad("the id %q must match %s", m.ID, checkID)
	case m.ID != filepath.Base(dir):
		bad("the id %q must be the name of the folder, %q", m.ID, filepath.Base(dir))
	case overlay && m.ID == registry.CoreGroup:
		bad("an overlay cannot have a module with the id %q", registry.CoreGroup)
	}
	for _, system := range m.OS {
		if system != "macos" && system != "linux" {
			bad("os: %q is not a system (macos, linux)", system)
		}
	}
	hosts := map[string][]string{"host": m.Host}
	for group, g := range m.Groups {
		for name, cmd := range g.Commands {
			if len(cmd.Host) > 0 {
				hosts["host of "+group+" "+name] = cmd.Host
			}
		}
	}
	for name, list := range hosts {
		for _, need := range list {
			if !slices.Contains(platform.HostNeeds, need) {
				bad("%s: %q is not a thing of a machine (%s)", name, need, strings.Join(platform.HostNeeds, ", "))
			}
		}
	}
	for name, list := range map[string][]string{"requires": m.Requires, "uses": m.Uses, "provides": m.Provides} {
		for _, id := range list {
			if !checkID.MatchString(id) {
				bad("%s: %q is not the id of a module", name, id)
			}
		}
	}
	if len(m.Provides) > 0 && !overlay {
		bad("provides is for a module of an overlay")
	}
	for _, id := range m.Extends {
		if _, ok := PointOf(id); !ok {
			bad("extends %q, which is not an extension point", id)
		} else if info, err := os.Stat(filepath.Join(dir, ExtDir, id+".sh")); err != nil || !info.Mode().IsRegular() {
			bad("extends %s, and the module has no %s", id, filepath.Join(ExtDir, id+".sh"))
		}
	}
	if entries, err := os.ReadDir(filepath.Join(dir, ExtDir)); err == nil {
		for _, entry := range entries {
			if id := strings.TrimSuffix(entry.Name(), ".sh"); !slices.Contains(m.Extends, id) {
				bad("%s is the file of no extension point that the manifest names in extends", filepath.Join(ExtDir, entry.Name()))
			}
		}
	}

	// The commands: every one has its entry script, and every script beside
	// the manifest is the entry script of a command or the part of one system.
	scripts := map[string]bool{}
	text := shellText(dir)
	for group, g := range m.Groups {
		if overlay && group == registry.CoreGroup && len(g.Commands) > 0 {
			bad("a module of an overlay cannot add a command without a group (the group %q)", registry.CoreGroup)
		}
		for name, c := range g.Commands {
			label := group + " " + name
			if !checkID.MatchString(name) {
				bad("%s: %q is not the name of a command", label, name)
			}
			args := slices.Clone(c.Args)
			for system, s := range c.Systems {
				args = append(args, s.Args...)
				scripts[name+"."+system+".sh"] = true
			}
			for _, a := range args {
				if problem := registry.ReservedFlagProblem(a.Name); problem != "" {
					bad("%s: %q: %s", label, a.Name, problem)
				}
			}
			if c.Builtin {
				if overlay {
					bad("%s: builtin is for a command that the binary of rigz runs itself", label)
				}
				continue
			}
			scripts[name+".sh"] = true
			if problem := scriptProblem(filepath.Join(dir, name+".sh")); problem != "" {
				bad("%s: %s", label, problem)
				continue
			}
			for _, a := range args {
				if !overlay {
					// The drift test of rigz compares its flags with its documents.
					break
				}
				for _, flag := range longFlag.FindAllString(a.Name, -1) {
					if !strings.Contains(text, flag) {
						bad("%s: the manifest names %s, and no script of the module does", label, flag)
					}
				}
			}
		}
	}
	// For a module of rigz itself the test of the registry has this rule, with
	// the helpers that it allows by name.
	entries, _ := os.ReadDir(dir)
	for _, entry := range entries {
		name := entry.Name()
		if !overlay || entry.IsDir() || !strings.HasSuffix(name, ".sh") || scripts[name] {
			continue
		}
		// A command may have one part per system beside its entry script.
		base := strings.TrimSuffix(strings.TrimSuffix(strings.TrimSuffix(name, ".sh"), ".macos"), ".linux")
		if base+".sh" == name || !scripts[base+".sh"] {
			bad("%s is the script of no command (a library belongs in lib/)", name)
		}
	}
	if entries, err := os.ReadDir(filepath.Join(dir, HooksDir)); err == nil {
		for _, entry := range entries {
			name := entry.Name()
			if !slices.Contains(Hooks, strings.TrimSuffix(name, ".sh")) || !strings.HasSuffix(name, ".sh") {
				bad("hooks/%s has not the name of a hook (%s)", name, strings.Join(Hooks, ", "))
			} else if problem := scriptProblem(filepath.Join(dir, HooksDir, name)); problem != "" {
				bad("hooks/%s: %s", name, problem)
			}
		}
	}

	// The rules for the scripts of a module of an overlay.
	if overlay {
		out = append(out, scriptRuleProblems(dir)...)
	}

	// The data: every download is pinned, and every app entry is in order.
	pins := filepath.Join(dir, "data", fetch.FileName)
	if _, err := os.Stat(pins); err == nil {
		if set, err := fetch.Load(pins); err != nil {
			bad("data/%s: %v", fetch.FileName, err)
		} else {
			for _, p := range set.Problems() {
				bad("data/%s: %s", fetch.FileName, p)
			}
		}
	}
	// The lists that the module names. Their file names become paths.
	var named struct {
		Lists []datalist.Spec `json:"lists"`
	}
	if data, err := os.ReadFile(filepath.Join(dir, registry.ManifestName)); err == nil && json.Unmarshal(data, &named) == nil {
		for _, spec := range named.Lists {
			if err := spec.ValidFile(); err != nil {
				bad("%v", err)
			}
		}
		if overlay && len(named.Lists) > 0 {
			bad("\"lists\" is for a module of rigz: a list of an overlay is not open to other overlays")
		}
	}
	if overlay {
		files, _ := filepath.Glob(filepath.Join(dir, "data", "apps.*.json"))
		for _, file := range files {
			system := strings.TrimSuffix(strings.TrimPrefix(filepath.Base(file), "apps."), ".json")
			for _, p := range apps.CheckExtra(file, system) {
				bad("data/%s: %s", filepath.Base(file), p)
			}
		}
		// A file that changes a list of a module in "uses".
		var names []string
		entries, _ := os.ReadDir(filepath.Join(dir, "data"))
		for _, entry := range entries {
			names = append(names, entry.Name())
		}
		if overlay {
			for _, found := range datalist.Unclaimed(names, listUses(dir)) {
				bad("data/%s has the name of a list of %s, and \"uses\" does not name %s: rigz does not read the file", found.Name, found.Owner, found.Owner)
			}
		}
		for _, found := range datalist.Find(names, listUses(dir)) {
			file := filepath.Join(dir, "data", found.Name)
			data, err := os.ReadFile(file)
			if err != nil {
				bad("data/%s: %v", found.Name, err)
				continue
			}
			for _, p := range datalist.Check(found.Spec, datalist.Extra{File: "data/" + found.Name, Data: data}) {
				bad("%s", p)
			}
		}
	}

	// No file leaves the folder: a link out of it would not be part of what a
	// person approves.
	_ = filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.Type()&fs.ModeSymlink == 0 {
			return nil
		}
		rel, _ := filepath.Rel(dir, path)
		target, err := os.Readlink(path)
		if err != nil || filepath.IsAbs(target) || !filepath.IsLocal(filepath.Join(filepath.Dir(rel), target)) {
			bad("%s is a link that points outside the module", rel)
		}
		return nil
	})
	sort.Strings(out)
	return out
}

// scriptProblem says what is wrong with a script that rigz starts, or "".
func scriptProblem(path string) string {
	info, err := os.Stat(path)
	switch {
	case err != nil || !info.Mode().IsRegular():
		return "no script " + filepath.Base(path)
	case info.Mode()&0o100 == 0:
		return filepath.Base(path) + " is not executable"
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return err.Error()
	}
	if !strings.HasPrefix(string(data), "#!") {
		return filepath.Base(path) + " does not start with #!"
	}
	return ""
}

// shellText is the text of every shell script of the module.
func shellText(dir string) string {
	var b strings.Builder
	_ = filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err == nil && !d.IsDir() && strings.HasSuffix(path, ".sh") {
			if data, err := os.ReadFile(path); err == nil {
				b.Write(data)
				b.WriteByte('\n')
			}
		}
		return nil
	})
	return b.String()
}

// ShellFiles lists the shell scripts of the module, for the lints.
func ShellFiles(dir string) []string {
	var out []string
	_ = filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err == nil && !d.IsDir() && strings.HasSuffix(path, ".sh") {
			out = append(out, path)
		}
		return nil
	})
	sort.Strings(out)
	return out
}

// listUses reads the "uses" of the manifest in dir.
func listUses(dir string) []string {
	data, err := os.ReadFile(filepath.Join(dir, registry.ManifestName))
	if err != nil {
		return nil
	}
	var m struct {
		Uses []string `json:"uses"`
	}
	_ = json.Unmarshal(data, &m)
	return m.Uses
}

// scriptRule is one rule of rigz for the scripts of a module (docs/design.md,
// "Validation"), as a pattern of one line.
type scriptRule struct {
	id      string
	pattern *regexp.Regexp
	message string
}

// scriptRules are the rules that Verify holds a module of an overlay to. The
// scripts of rigz itself are held to them by its own tests, with the cases
// that rigz allows by name. A pattern reads one line, so it finds the plain
// case; a path in a variable or a call that is built at run time passes.
var scriptRules = []scriptRule{
	{"uname", regexp.MustCompile(`(^|[^[:alnum:]_.$/-])uname([[:space:]]|\)|$)`),
		`asks uname: the manifest says the system ("os", or a part <command>.<os>.sh)`},
	{"sudo", regexp.MustCompile(`(^|[;&|(]|\b(then|do|else|if|while|exec|command)[[:space:]])[[:space:]]*sudo([[:space:]]|$)`),
		`calls sudo: a command with the tag needs-sudo calls run_elevated (lib/engine.sh)`},
	{"startup-file", regexp.MustCompile(`(>>?|\btee[[:space:]]+(-a[[:space:]]+)?|\bsed[[:space:]]+-i[^|;]*)[[:space:]]*[^[:space:]|;]*\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|profile)\b`),
		`writes a startup file: the code for the shell of a module is its shell/init.zsh`},
	{"download-to-shell", regexp.MustCompile(`\b(curl|wget)\b[^|;]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z|da|k)?sh\b|\b(ba|z|da|k)?sh[[:space:]]+(-c[[:space:]]+)?["']?(<\(|\$\()[[:space:]]*(curl|wget)\b`),
		`runs a download in a shell: a download is pinned with a version and a sha256, and saved first`},
}

// ruleOK is the mark of one justified case, at the end of its line.
var ruleOK = regexp.MustCompile(`#[[:space:]]*idiom-ok:[[:space:]]*([a-z-]+)`)

// scriptRuleProblems reads every shell script of the module, without its
// tests, and lists the lines that break a rule. A comment line is not read.
func scriptRuleProblems(dir string) []string {
	var out []string
	tests := filepath.Join(dir, "tests") + string(filepath.Separator)
	for _, path := range ShellFiles(dir) {
		if strings.HasPrefix(path, tests) {
			continue
		}
		data, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		rel, _ := filepath.Rel(dir, path)
		for n, line := range strings.Split(string(data), "\n") {
			if strings.HasPrefix(strings.TrimSpace(line), "#") {
				continue
			}
			allowed := ""
			if m := ruleOK.FindStringSubmatch(line); m != nil {
				allowed = m[1]
			}
			for _, rule := range scriptRules {
				if rule.id != allowed && rule.pattern.MatchString(line) {
					out = append(out, fmt.Sprintf("%s:%d %s (one justified case: # idiom-ok: %s, with the reason)", filepath.ToSlash(rel), n+1, rule.message, rule.id))
				}
			}
		}
	}
	return out
}
