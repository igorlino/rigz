package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/overlay"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

const overlayUsage = `Usage:
  rigz overlay add <folder | git address> [--name <name>] [--ref <ref>] [--dev]
                                   show what the overlay brings, ask, and register it
  rigz overlay list [-j]           the overlays, their origin and their state
  rigz overlay update <name>       take the content of the origin again; ask when it brings more
  rigz overlay remove <name> [-y] [-n] [--force]
                                   run the uninstall hooks of its modules, then forget it
  rigz overlay names [-c]          write the command name of each overlay that asks for one
                                   (a shim of justz); add, update and remove do it too

Flags:
      --name <name>  add: the name of the overlay (default: the name of the folder or repository)
      --ref <ref>    add: the branch, tag or commit of a git address (default: its main branch)
      --dev          add: use the folder itself, without a copy and without a check of its
                     content; for the author of an overlay
      --force        remove: forget the overlay also when an uninstall hook failed
  -c, --check        names: check the command names, and write nothing
  -j, --json         Print JSON
  -y, --yes          remove: answer yes to the confirmation
  -n, --dry-run      remove: print what would change; change nothing
  -h, --help         Print this help

An overlay is a folder with modules/<id>/module.json, like rigz itself. rigz keeps a copy in
~/.config/rigz/overlays/<name> and the approved content in ~/.config/rigz/overlays.json.
A git address is pinned to one commit; only 'rigz overlay update' moves the pin.
The approval is for a content: an overlay whose files differ is left out until
'rigz overlay update' has shown the difference. 'add' and a new approval need a
terminal: no flag answers for the person.
`

// gitAddress matches what git clones from: an address with a scheme, or the
// short form of ssh. A folder on this machine is no git address here: rigz
// copies a folder as it is.
var gitAddress = regexp.MustCompile(`^([a-z][a-z0-9+.-]*://|[A-Za-z0-9_.-]+@[A-Za-z0-9.-]+:)[^\s]+$`)

// refPattern is a branch, a tag or a commit. It cannot start with a dash, so
// it never reads as a flag of git.
var refPattern = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_./-]*$`)

// overlayFlags are the flags of "rigz overlay".
type overlayFlags struct {
	name, ref                     string
	dev, force, json, yes, dryRun bool
	// check is "names --check": report, and write nothing.
	check bool
	words []string
}

// runOverlay handles "rigz overlay <command>".
func runOverlay(args []string, e env) int {
	if len(args) == 0 || args[0] == "-h" || args[0] == "--help" {
		fmt.Fprint(e.stdout, overlayUsage)
		return exit.OK
	}
	var f overlayFlags
	rest := args[1:]
	for i := 0; i < len(rest); i++ {
		a := rest[i]
		value := func() (string, bool) {
			if i+1 >= len(rest) {
				fmt.Fprintf(e.stderr, "rigz: %s needs a value.\n%s", a, overlayUsage)
				return "", false
			}
			i++
			return rest[i], true
		}
		var ok bool
		switch a {
		case "--name":
			if f.name, ok = value(); !ok {
				return exit.Usage
			}
		case "--ref":
			if f.ref, ok = value(); !ok {
				return exit.Usage
			}
		case "--dev":
			f.dev = true
		case "-c", "--check":
			f.check = true
		case "--force":
			f.force = true
		case "-j", "--json":
			f.json = true
		case "-y", "--yes":
			f.yes = true
		case "-n", "--dry-run":
			f.dryRun = true
		case "-h", "--help":
			fmt.Fprint(e.stdout, overlayUsage)
			return exit.OK
		default:
			if strings.HasPrefix(a, "-") {
				fmt.Fprintf(e.stderr, "rigz: overlay %s has no flag %s\n%s", args[0], a, overlayUsage)
				return exit.Usage
			}
			f.words = append(f.words, a)
		}
	}
	allowed := map[string][]string{
		"add":    {"--name", "--ref", "--dev"},
		"list":   {"--json"},
		"update": {},
		"remove": {"--yes", "--dry-run", "--force"},
		"names":  {"--check"},
	}
	flags, known := allowed[args[0]]
	if !known {
		fmt.Fprintf(e.stderr, "rigz: overlay has no command %q\n%s", args[0], overlayUsage)
		return exit.Usage
	}
	for name, set := range map[string]bool{
		"--name": f.name != "", "--ref": f.ref != "", "--dev": f.dev, "--force": f.force,
		"--json": f.json, "--yes": f.yes, "--dry-run": f.dryRun, "--check": f.check,
	} {
		if set && !slices.Contains(flags, name) {
			fmt.Fprintf(e.stderr, "rigz: overlay %s has no flag %s\n%s", args[0], name, overlayUsage)
			return exit.Usage
		}
	}
	want := 1
	if args[0] == "list" || args[0] == "names" {
		want = 0
	}
	if len(f.words) != want {
		what := map[string]string{"add": "one folder or one git address", "list": "no word", "names": "no word", "update": "the name of one overlay", "remove": "the name of one overlay"}[args[0]]
		fmt.Fprintf(e.stderr, "rigz: overlay %s takes %s.\n%s", args[0], what, overlayUsage)
		return exit.Usage
	}
	s, code := open(e)
	if s == nil {
		return code
	}
	switch args[0] {
	case "add":
		return overlayAdd(e, s, f)
	case "list":
		return overlayList(e, s, f.json)
	case "update":
		return overlayUpdate(e, s, f.words[0])
	case "names":
		return overlayNames(e, s, f.check)
	}
	return overlayRemove(e, f)
}

// overlayStore is the folder that holds the copies of the overlays.
func overlayStore(cfgDir string) string {
	return filepath.Join(cfgDir, overlay.Dir)
}

// git runs git and returns what it printed, without the last line end.
func git(e env, args ...string) (string, error) {
	out, code, err := e.runCapture(append([]string{"git"}, args...), e.environ())
	if err != nil {
		return "", fmt.Errorf("cannot run git: %w", err)
	}
	if code != 0 {
		return "", fmt.Errorf("git %s failed with exit %d", args[0], code)
	}
	return strings.TrimSpace(string(out)), nil
}

// stage puts the content of the origin into a new folder below the store and
// returns the folder and, for a git address, the commit. The caller removes
// the folder, or gives it its name.
func stage(e env, store, origin string, isGit bool, ref string) (dir, commit string, err error) {
	if err := os.MkdirAll(store, 0o700); err != nil {
		return "", "", err
	}
	if dir, err = os.MkdirTemp(store, ".new-"); err != nil {
		return "", "", err
	}
	defer func() {
		if err != nil {
			os.RemoveAll(dir)
		}
	}()
	if !isGit {
		// MkdirTemp made the folder; Copy fills it.
		return dir, "", overlay.Copy(origin, dir)
	}
	if _, err = git(e, "clone", "--quiet", "--no-hardlinks", "--", origin, dir); err != nil {
		// git says why above. A private repository is the usual reason: git
		// could not sign in, or could not ask.
		return dir, "", fmt.Errorf("%w. For a private repository, use an address that git can sign in to without a question (an SSH address, or https with a credential helper), or add a checkout: rigz overlay add <folder>", err)
	}
	if ref != "" {
		if _, err = git(e, "-C", dir, "checkout", "--quiet", "--detach", ref, "--"); err != nil {
			// A branch of the origin that is not the main one.
			if _, err = git(e, "-C", dir, "checkout", "--quiet", "--detach", "origin/"+ref, "--"); err != nil {
				return dir, "", fmt.Errorf("the origin has no branch, tag or commit %q", ref)
			}
		}
	}
	if commit, err = git(e, "-C", dir, "rev-parse", "--verify", "HEAD^{commit}"); err != nil {
		return dir, "", err
	}
	if len(commit) < 40 {
		return dir, "", fmt.Errorf("git gave no full commit hash: %q", commit)
	}
	return dir, commit, nil
}

// defaultName makes the name of an overlay from its folder or its address.
func defaultName(origin string) string {
	base := strings.TrimSuffix(strings.TrimRight(origin, "/"), ".git")
	if i := strings.LastIndexAny(base, "/:"); i >= 0 {
		base = base[i+1:]
	}
	var b strings.Builder
	for _, r := range strings.ToLower(base) {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			b.WriteRune(r)
		default:
			b.WriteByte('-')
		}
	}
	return strings.Trim(b.String(), "-")
}

// printSummary prints what an overlay brings, one part per heading.
func printSummary(e env, sum overlay.Summary) {
	for _, part := range sum.Parts() {
		if len(part.Lines) == 0 {
			continue
		}
		fmt.Fprintf(e.stdout, "  %s:\n", part.Title)
		for _, line := range part.Lines {
			// A person approves what this screen shows. A name in the overlay must
			// not be able to hide a row, or to draw one that is not there.
			fmt.Fprintf(e.stdout, "    %s\n", termtext.Line(line))
		}
	}
}

// loadFaults lists the modules of the folder that rigz would leave out beside
// the modules that it has now, with the reason.
func loadFaults(s *session, name, dir string) []string {
	roots := slices.Clone(s.roots)
	roots = slices.DeleteFunc(roots, func(r registry.Root) bool { return r.Source == name })
	root := registry.Root{Source: name, Dir: filepath.Join(dir, registry.ModulesDir)}
	roots = append(roots, root)
	_, faults, err := registry.LoadAll(roots, s.cfg.Modules.Disabled)
	if err != nil {
		return []string{err.Error()}
	}
	modules, err := module.Load(roots, s.system, s.cfg.Modules.Disabled, faults, s.host...)
	if err != nil {
		return []string{err.Error()}
	}
	var out []string
	for _, m := range modules {
		if m.Source == name && !m.Enabled && !m.OtherSystem {
			out = append(out, m.ID+": "+m.Reason)
		}
	}
	return out
}

// approve asks the person. No flag answers here: the approval of an overlay
// is the one moment at which a person reads what it brings.
func approve(e env, question string) int {
	if !interactive(e) {
		fmt.Fprintf(e.stderr, "rigz: %s\nNobody can answer here: run it in a terminal.\n", question)
		return exit.NeedsPerson
	}
	if !ask(e, question) {
		fmt.Fprintln(e.stderr, "rigz: stopped, nothing was changed.")
		return exit.Refused
	}
	return exit.OK
}

// overlayAdd registers an overlay after the person has seen what it brings.
func overlayAdd(e env, s *session, f overlayFlags) int {
	origin := f.words[0]
	isGit := false
	if info, err := os.Stat(origin); err == nil && info.IsDir() {
		abs, err := filepath.Abs(origin)
		if err != nil {
			fmt.Fprintf(e.stderr, "rigz: %v\n", err)
			return exit.Failed
		}
		origin = abs
	} else if gitAddress.MatchString(origin) {
		isGit = true
	} else {
		fmt.Fprintf(e.stderr, "rigz: %q is not a folder and not a git address (https://..., ssh://..., git@host:path).\n", origin)
		return exit.Usage
	}
	switch {
	case f.dev && isGit:
		fmt.Fprintln(e.stderr, "rigz: --dev is for a folder on this machine, not for a git address.")
		return exit.Usage
	case f.ref != "" && !isGit:
		fmt.Fprintln(e.stderr, "rigz: --ref is for a git address; a folder is copied as it is.")
		return exit.Usage
	case f.ref != "" && !refPattern.MatchString(f.ref):
		fmt.Fprintf(e.stderr, "rigz: %q is not the name of a branch, a tag or a commit.\n", f.ref)
		return exit.Usage
	}
	name := f.name
	if name == "" {
		name = defaultName(origin)
	}
	if !overlay.ValidName(name) {
		fmt.Fprintf(e.stderr, "rigz: %q cannot be the name of an overlay: lower case letters, digits and dashes, and not %q. Give one with --name.\n", name, registry.CoreSource)
		return exit.Usage
	}
	list, err := overlay.Load(s.cfgDir)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	if _, i := list.Find(name); i >= 0 {
		fmt.Fprintf(e.stderr, "rigz: an overlay with the name %s is registered (new content: rigz overlay update %s; another name: --name).\n", name, name)
		return exit.Refused
	}
	store := overlayStore(s.cfgDir)
	entry := overlay.Entry{Name: name, Origin: origin, Git: isGit, Ref: f.ref, Dev: f.dev, Added: e.now().UTC().Format(time.RFC3339)}
	dir := origin
	if !f.dev {
		var err error
		if dir, entry.Commit, err = stage(e, store, origin, isGit, f.ref); err != nil {
			fmt.Fprintf(e.stderr, "rigz: cannot take the content of %s: %v\n", origin, err)
			return exit.Failed
		}
		defer os.RemoveAll(dir)
	}
	sum, err := overlay.Describe(dir)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	fmt.Fprintf(e.stdout, "The overlay %s, from %s", name, termtext.Line(origin))
	if entry.Commit != "" {
		fmt.Fprintf(e.stdout, " at commit %s", entry.Commit)
	}
	fmt.Fprint(e.stdout, ", brings:\n")
	printSummary(e, sum)
	if faults := loadFaults(s, name, dir); len(faults) > 0 {
		fmt.Fprint(e.stdout, "  rigz would leave these modules out:\n")
		for _, line := range faults {
			fmt.Fprintf(e.stdout, "    %s\n", termtext.Line(line))
		}
	}
	if f.dev {
		fmt.Fprintf(e.stdout, "  With --dev rigz reads the folder itself. Every later change of it runs without a question.\n")
	}
	fmt.Fprint(e.stdout, "Its hooks, its commands and its shell code run as you. Read them before you say yes.\n")
	if code := approve(e, "Register the overlay "+name+"?"); code != exit.OK {
		return code
	}
	entry.Approved = sum
	entry.Path = dir
	if !f.dev {
		entry.Path = filepath.Join(store, name)
		if _, err := os.Lstat(entry.Path); err == nil {
			fmt.Fprintf(e.stderr, "rigz: %s exists and is no registered overlay. Move it away, or give another name with --name.\n", entry.Path)
			return exit.Refused
		}
		if err := os.Rename(dir, entry.Path); err != nil {
			fmt.Fprintf(e.stderr, "rigz: %v\n", err)
			return exit.Failed
		}
		if entry.Hash, entry.Quick, err = hashes(entry.Path); err != nil {
			fmt.Fprintf(e.stderr, "rigz: %v\n", err)
			return exit.Failed
		}
	}
	list.Overlays = append(list.Overlays, entry)
	if err := overlay.Save(s.cfgDir, list); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	fmt.Fprintf(e.stdout, "Registered %s. Install what its modules need: rigz setup\n", name)
	syncNames(e)
	return exit.OK
}

// hashes returns the two hashes of the content of a folder.
func hashes(dir string) (hash, quick string, err error) {
	if hash, err = overlay.Hash(dir); err != nil {
		return "", "", err
	}
	quick, err = overlay.Quick(dir)
	return hash, quick, err
}

// overlayList prints every registered overlay.
func overlayList(e env, s *session, asJSON bool) int {
	type row struct {
		overlay.Entry
		InUse   bool     `json:"inUse"`
		Reason  string   `json:"reason,omitempty"`
		Modules []string `json:"modules"`
	}
	rows := []row{}
	for _, o := range s.overlays {
		r := row{Entry: o.Entry, InUse: o.Reason == "", Reason: o.Reason, Modules: []string{}}
		for _, m := range s.modules {
			if m.Source == o.Name {
				r.Modules = append(r.Modules, m.ID)
			}
		}
		rows = append(rows, r)
	}
	if asJSON {
		doc := struct {
			Schema   int   `json:"schema"`
			Overlays []row `json:"overlays"`
		}{engine.Schema, rows}
		enc := json.NewEncoder(e.stdout)
		enc.SetIndent("", "  ")
		enc.SetEscapeHTML(false)
		_ = enc.Encode(doc)
		return exit.OK
	}
	if len(rows) == 0 {
		fmt.Fprintln(e.stdout, "No overlay is registered (add one: rigz overlay add <folder | git address>).")
		return exit.OK
	}
	for _, r := range rows {
		state := "in use"
		switch {
		case r.Reason != "":
			state = "left out: " + r.Reason
		case r.Dev:
			state = "in use, folder of its author, content not checked"
		}
		from := r.Origin
		if r.Commit != "" {
			// The list of overlays is a file that a person can edit: a commit can be short.
			from += " @ " + r.Commit[:min(12, len(r.Commit))]
		}
		fmt.Fprintf(e.stdout, "%-16s %s\n  %s\n  modules: %s\n", r.Name, termtext.Line(state), termtext.Line(from), termtext.Line(strings.Join(r.Modules, " ")))
	}
	return exit.OK
}

// overlayUpdate takes the content of the origin again. It asks when the new
// content brings a hook, shell code, an extension point, root rights or a
// download that the person has not approved.
func overlayUpdate(e env, s *session, name string) int {
	list, err := overlay.Load(s.cfgDir)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	entry, i := list.Find(name)
	if i < 0 {
		fmt.Fprintf(e.stderr, "rigz: %q is not an overlay (see: rigz overlay list)\n", name)
		return exit.Usage
	}
	if entry.Dev {
		fmt.Fprintf(e.stdout, "%s is the folder of its author: rigz reads %s itself, so there is nothing to update.\n", name, entry.Path)
		return exit.OK
	}
	store := overlayStore(s.cfgDir)
	dir, commit, err := stage(e, store, entry.Origin, entry.Git, entry.Ref)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: cannot take the content of %s: %v\n", entry.Origin, err)
		return exit.Failed
	}
	defer os.RemoveAll(dir)
	hash, _, err := hashes(dir)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	// The copy in use can differ from what was approved; then it is replaced also
	// when the origin has nothing new.
	have, _ := overlay.Hash(entry.Path)
	if hash == entry.Hash && have == entry.Hash {
		fmt.Fprintf(e.stdout, "%s is up to date.\n", name)
		return exit.OK
	}
	sum, err := overlay.Describe(dir)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	if hash == entry.Hash {
		fmt.Fprintf(e.stdout, "The copy of %s differs from what was approved; the origin has the approved content. rigz takes it again.\n", name)
	} else {
		fmt.Fprintf(e.stdout, "The origin of %s has new content.\n", name)
	}
	if entry.Commit != "" && commit != entry.Commit {
		fmt.Fprintf(e.stdout, "  commit %s -> %s\n", entry.Commit, commit)
		if log, err := git(e, "-C", dir, "log", "--oneline", "--no-decorate", "-n", "20", entry.Commit+".."+commit); err == nil && log != "" {
			for _, line := range strings.Split(log, "\n") {
				// The subject of a commit is text of whoever wrote the commit.
				fmt.Fprintf(e.stdout, "    %s\n", termtext.Line(line))
			}
		}
	}
	for _, part := range changed(entry.Approved, sum) {
		fmt.Fprintf(e.stdout, "  %s\n", termtext.Line(part))
	}
	if faults := loadFaults(s, name, dir); len(faults) > 0 {
		fmt.Fprint(e.stdout, "  rigz would leave these modules out:\n")
		for _, line := range faults {
			fmt.Fprintf(e.stdout, "    %s\n", termtext.Line(line))
		}
	}
	if added := sum.New(entry.Approved); len(added) > 0 {
		fmt.Fprint(e.stdout, "It brings what you have not approved:\n")
		for _, line := range added {
			fmt.Fprintf(e.stdout, "    %s\n", termtext.Line(line))
		}
		if code := approve(e, "Approve the new content of "+name+"?"); code != exit.OK {
			return code
		}
	}
	old := filepath.Join(store, ".old-"+name)
	os.RemoveAll(old)
	if err := os.Rename(entry.Path, old); err != nil && !os.IsNotExist(err) {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	if err := os.Rename(dir, entry.Path); err != nil {
		// Put the old content back, so that the overlay is never half there.
		_ = os.Rename(old, entry.Path)
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	os.RemoveAll(old)
	entry.Commit, entry.Approved = commit, sum
	if entry.Hash, entry.Quick, err = hashes(entry.Path); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	list.Overlays[i] = entry
	if err := overlay.Save(s.cfgDir, list); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	fmt.Fprintf(e.stdout, "Updated %s. Apply it: rigz setup\n", name)
	syncNames(e)
	return exit.OK
}

// changed lists what one summary has and the other does not, part by part.
func changed(old, now overlay.Summary) []string {
	var out []string
	a, b := old.Parts(), now.Parts()
	for i := range a {
		for _, line := range b[i].Lines {
			if !slices.Contains(a[i].Lines, line) {
				out = append(out, "+ "+b[i].Title+": "+line)
			}
		}
		for _, line := range a[i].Lines {
			if !slices.Contains(b[i].Lines, line) {
				out = append(out, "- "+a[i].Title+": "+line)
			}
		}
	}
	return out
}

// overlayRemove runs the uninstall hook of each module of the overlay, in the
// reverse order, then forgets the overlay. When a hook fails the overlay stays
// registered, unless --force is given; then rigz names what was left behind.
func overlayRemove(e env, f overlayFlags) int {
	name := f.words[0]
	r, _, code := newRun(e, "overlay remove", runFlags{dryRun: f.dryRun})
	if r == nil {
		return code
	}
	s := r.s
	list, err := overlay.Load(s.cfgDir)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	entry, i := list.Find(name)
	if i < 0 {
		fmt.Fprintf(e.stderr, "rigz: %q is not an overlay (see: rigz overlay list)\n", name)
		return exit.Usage
	}
	var mine []module.Module
	for _, m := range s.modules {
		if m.Source == name {
			mine = append(mine, m)
		}
	}
	// A module of another source that requires one of these would stop loading.
	for _, m := range mine {
		for _, id := range module.Dependents(s.modules, m.ID) {
			if other, _ := module.Find(s.modules, id); other.Source != name {
				fmt.Fprintf(e.stderr, "rigz: the module %s requires %s of this overlay. Remove or disable it first.\n", id, m.ID)
				return exit.Refused
			}
		}
	}
	slices.Reverse(mine)
	if !f.dryRun {
		if code := confirm(e, f.yes, fmt.Sprintf("Remove what the modules of the overlay %s installed and configured, and forget the overlay?", name)); code != exit.OK {
			return code
		}
	}
	var left []string
	for _, m := range mine {
		if !m.Enabled || !m.Has(module.Uninstall) {
			if f.dryRun {
				fmt.Fprintf(e.stdout, "%s: no uninstall hook to run.\n", m.ID)
			}
			continue
		}
		stop, code := r.sudo([]module.Module{m}, module.Uninstall)
		if code != exit.OK {
			return code
		}
		res := r.live(m, module.Uninstall)
		stop()
		if !res.Good() {
			left = append(left, m.ID)
		}
	}
	if f.dryRun {
		fmt.Fprintf(e.stdout, "rigz would forget the overlay %s.\n", name)
		return exit.OK
	}
	if len(left) > 0 && !f.force {
		fmt.Fprintf(e.stderr, "rigz: the uninstall hook of %s did not end well, so the overlay %s stays registered.\nRepair it and run the command again, or forget the overlay as it is: rigz overlay remove %s --force\n", strings.Join(left, ", "), name, name)
		return exit.Failed
	}
	list.Overlays = slices.Delete(list.Overlays, i, i+1)
	if err := overlay.Save(s.cfgDir, list); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	// The copy is of rigz; the folder of an author is not.
	if !entry.Dev && filepath.Dir(entry.Path) == overlayStore(s.cfgDir) {
		_ = os.RemoveAll(entry.Path)
	}
	for _, m := range mine {
		_ = os.RemoveAll(filepath.Join(s.state, "modules", m.ID))
	}
	fmt.Fprintf(e.stdout, "Forgot the overlay %s.\n", name)
	if len(left) > 0 {
		fmt.Fprintf(e.stdout, "Left behind: what these modules installed, because their uninstall hook failed: %s\n", strings.Join(left, ", "))
	}
	syncNames(e)
	return exit.OK
}
