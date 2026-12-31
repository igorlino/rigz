package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	"github.com/igorlino/rigz/internal/apps"
	"github.com/igorlino/rigz/internal/bashfind"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/overlay"
	"github.com/igorlino/termtext"
)

// The apps group is run by the binary: it reads the catalog, checks it and
// selects the apps (internal/apps), and asks the backend script of the module
// to drive the package managers. The exit codes of the group are made here.

// unitSep separates the fields of a row that rigz passes to the backend, and
// of a line that the backend answers with. It is not white space, so the
// "read" of bash keeps an empty field.
const unitSep = "\x1f"

const appsBackend = "modules/apps/lib/backend.sh"

const appsUsage = `Usage: rigz apps <command> [flags]

Commands:
  list       List the curated desktop apps with category, tier, source and status
  check      Verify that the curated desktop apps are installed and in order
  install    Install the missing core apps, or the apps that a flag names
  uninstall  Remove curated apps (needs -k, -C, -s or -r; never removes every app at once)
  validate   Check the app catalog, and compare it with the manifest and the Brewfile
  bundle     Run Homebrew Bundle against the Brewfile, or write its block of curated apps

Flags of list, check, install and uninstall:
  -C, --category <cat>  Only the apps of a category of the catalog
  -t, --tier <tier>     Only the apps of a tier: core (a setup installs them) or optional
  -k, --key <app>       One app, by its key (see: rigz apps list)
  -s, --source <src>    Only the apps of one source: %s
  -a, --all             check, install: the optional apps too
  -f, --force           install: install again an app that is there
  -r, --retired         uninstall: remove the installed apps that the catalog retired
  -j, --json            list, check: print JSON (apps, retired, summary); check keeps its exit code
  -n, --dry-run         install, uninstall: print what would run
  -Q, --quit            install -f, uninstall: quit a running app first (unsaved work in it is
                        lost). Without it a running app is left alone; a terminal asks first
  -h, --help            Print this help

Flags of bundle:
  -c, --check           Check that everything in the Brewfile is installed (the default)
  -i, --install         Install everything in the Brewfile
  -g, --generate        Write the block of curated apps of the Brewfile from the catalog
  -p, --path            Print the path of the Brewfile
  -l, --left            List what left the Brewfile and is still installed
  -x, --prune           Uninstall the formulae that left the Brewfile, after a question. A formula
                        that another one needs, or that came as a dependency, stays
  -y, --yes             With -x: uninstall without the question
  -n, --dry-run         Print what would run; with -x, what would be uninstalled

Exit codes of install and uninstall: 0 done, 1 failed, 3 everything else ran and an App Store
app waits for a person, 4 refused only because an app is running (quit it, or add -Q).

An app from the Mac App Store needs a terminal and an App Store sign-in. Without a terminal,
install leaves it out and exits 3; run 'rigz apps install -s mas' later.
A retired app is never removed without a request: install and check name it, and
'rigz apps uninstall -r' removes it and gives the app that replaces it the default handlers.
A disk image or a .deb is pinned in the catalog with a version and a sha256, and rigz checks the
file before anything is installed.
`

// appsCommands are the commands of the apps group.
var appsCommands = map[string]func(r *appsRun, f appsFlags) int{
	"list":      (*appsRun).list,
	"check":     (*appsRun).check,
	"install":   (*appsRun).install,
	"uninstall": (*appsRun).uninstall,
	"validate":  (*appsRun).validate,
	"bundle":    (*appsRun).bundle,
}

// appsFlags are the flags of the apps commands.
type appsFlags struct {
	// yes answers the question of bundle -x.
	yes                            bool
	filter                         apps.Filter
	force, dryRun, json, quit      bool
	retired                        bool
	bundle                         string
	help                           bool
	bundleSet, categorySet, keySet bool
}

// flagsOf names the flags that each command takes; any other one is a usage error.
var appsFlagsOf = map[string]string{
	"list":      "C t s j",
	"check":     "C t s k a j",
	"install":   "C t s k a f n Q",
	"uninstall": "C s k n Q r",
	"validate":  "",
	"bundle":    "c i g p n l x y",
}

var appsLong = map[string]string{
	"--category": "C", "--tier": "t", "--source": "s", "--key": "k", "--all": "a", "--force": "f",
	"--dry-run": "n", "--json": "j", "--quit": "Q", "--retired": "r", "--check": "c", "--install": "i",
	"--generate": "g", "--path": "p", "--help": "h", "--left": "l", "--prune": "x", "--yes": "y",
}

func parseApps(command string, args []string) (appsFlags, error) {
	f := appsFlags{bundle: "check"}
	allowed := strings.Fields(appsFlagsOf[command])
	for i := 0; i < len(args); i++ {
		arg := args[i]
		short := strings.TrimPrefix(arg, "-")
		if long, ok := appsLong[arg]; ok {
			short = long
		} else if !strings.HasPrefix(arg, "-") || len(short) != 1 {
			return f, fmt.Errorf("unknown argument %q", arg)
		}
		if short == "h" {
			f.help = true
			return f, nil
		}
		ok := false
		for _, a := range allowed {
			ok = ok || a == short
		}
		if !ok {
			return f, fmt.Errorf("unknown flag %q of apps %s", arg, command)
		}
		value := func() (string, error) {
			if i+1 >= len(args) {
				return "", fmt.Errorf("%s requires a value", arg)
			}
			i++
			return args[i], nil
		}
		var err error
		switch short {
		case "C":
			f.filter.Category, err = value()
		case "t":
			f.filter.Tier, err = value()
		case "s":
			f.filter.Source, err = value()
		case "k":
			f.filter.Key, err = value()
		case "a":
			// Every app: a category, a tier or a key that came before no longer narrows.
			f.filter = apps.Filter{All: true, Source: f.filter.Source}
		case "f":
			f.force = true
		case "n":
			f.dryRun = true
		case "j":
			f.json = true
		case "Q":
			f.quit = true
		case "r":
			f.retired = true
		case "c":
			f.bundle = "check"
		case "i":
			f.bundle = "install"
		case "g":
			f.bundle = "generate"
		case "p":
			f.bundle = "path"
		case "l":
			f.bundle = "left"
		case "x":
			f.bundle = "prune"
		case "y":
			f.yes = true
		}
		if err != nil {
			return f, err
		}
	}
	return f, nil
}

// appsRun is one run of a command of the apps group.
type appsRun struct {
	e       env
	s       *session
	m       module.Module
	command string
	cat     *apps.Catalog
	paths   apps.Paths
	// brewfile is the Brewfile that brew reads: the copy with the lines of the
	// overlays when there is one, else the file of rigz.
	brewfile string
	// rows is the file that holds the catalog for the backend.
	rows string
}

// runApps is "rigz apps <command>".
func runApps(s *session, command string, args []string, e env) int {
	f, err := parseApps(command, args)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\nRun 'rigz help apps %s' for its flags.\n", err, command)
		return exit.Usage
	}
	if f.help {
		fmt.Fprintf(e.stdout, appsUsage, strings.Join(apps.SourceNames(s.system), ", "))
		return exit.OK
	}
	m, _ := module.Find(s.modules, "apps")
	r := &appsRun{e: e, s: s, m: m, command: command}
	r.paths = appsPaths(e, s)
	// The Brewfile that brew reads has the lines of the overlays; the one that
	// "bundle -g" writes is the file of rigz.
	r.brewfile = r.paths.Brewfile
	if name := filepath.Base(r.paths.Brewfile); r.paths.Brewfile == filepath.Join(m.Dir, "data", name) {
		r.brewfile = s.listPath(m, name)
	}
	if command == "bundle" && f.bundle == "path" {
		fmt.Fprintln(e.stdout, r.brewfile)
		return exit.OK
	}
	seenFile := filepath.Join(s.state, "lists", "apps", overlay.AppsPrefix+s.system+".json"+seenSuffix)
	r.paths.Seen = loadSeen(seenFile)
	if r.cat, err = apps.Load(r.paths, s.system); err != nil {
		fmt.Fprintf(e.stderr, "❌ %s\n", upperFirst(err.Error()))
		return exit.Failed
	}
	saveSeen(seenFile, r.paths.Seen)
	for _, note := range r.cat.Notes {
		fmt.Fprintf(e.stderr, "rigz: %s\n", note)
	}
	if err := r.cat.Check(f.filter); err != nil {
		fmt.Fprintf(e.stderr, "❌ %s\n", upperFirst(err.Error()))
		return exit.Usage
	}
	defer r.cleanup()
	return appsCommands[command](r, f)
}

func upperFirst(s string) string {
	if s == "" {
		return s
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

func (r *appsRun) cleanup() {
	if r.rows != "" {
		os.Remove(r.rows)
	}
}

// writeRows writes the catalog for the backend, once.
func (r *appsRun) writeRows() error {
	if r.rows != "" {
		return nil
	}
	var b strings.Builder
	for _, a := range r.cat.Apps {
		spec, version := "", ""
		if d := a.DefaultHandler; d != nil {
			spec = strings.Join(append([]string{d.BundleID}, d.UTIs...), " ")
		}
		if a.Download != nil {
			version = a.Download.Version
		}
		b.WriteString(strings.Join([]string{"app", a.Key, a.Source, a.Package, a.Bundle, a.Process,
			a.Hooks["install"], a.Hooks["uninstall"], a.Hooks["check"], spec, version}, unitSep) + "\n")
	}
	for _, t := range r.cat.Retired {
		b.WriteString(strings.Join([]string{"retired", t.Key, t.Source, t.Package, t.Bundle, t.ReplacedBy, t.Reason}, unitSep) + "\n")
	}
	file, err := os.CreateTemp("", "rigz-apps-*")
	if err != nil {
		return err
	}
	defer file.Close()
	if _, err := file.WriteString(b.String()); err != nil {
		os.Remove(file.Name())
		return err
	}
	r.rows = file.Name()
	return nil
}

// backend builds the call of the backend script: the program, its arguments
// and its environment.
func (r *appsRun) backend(extra []string, verb string, args ...string) ([]string, []string, error) {
	if err := r.writeRows(); err != nil {
		return nil, nil, err
	}
	bash, err := r.e.findBash()
	if err != nil {
		return nil, nil, fmt.Errorf("the scripts need bash %d, and this machine has none. Install it: brew install bash", bashfind.MinMajor)
	}
	argv := append([]string{bash, filepath.Join(r.s.dir, appsBackend), verb}, args...)
	environ := append(r.s.scriptEnv(r.e, r.m), "APPS_ROWS="+r.rows)
	return argv, append(environ, extra...), nil
}

// appState is what the backend found out about one app.
type appState struct {
	path    string
	healthy bool
	note    string
	// handler is the state of the default-handler policy: none, unknown, true or false.
	handler, missing string
}

// status asks the backend for the state of the apps, and of every retired app.
func (r *appsRun) status(list []apps.App) (map[string]appState, map[string]string, error) {
	keys := make([]string, 0, len(list))
	for _, a := range list {
		keys = append(keys, a.Key)
	}
	argv, environ, err := r.backend(nil, "status", keys...)
	if err != nil {
		return nil, nil, err
	}
	out, code, err := r.e.runCapture(argv, environ)
	if err != nil {
		return nil, nil, err
	}
	if code != 0 {
		return nil, nil, fmt.Errorf("the backend of the apps module ended with exit code %d", code)
	}
	states, retired := map[string]appState{}, map[string]string{}
	for _, line := range strings.Split(string(out), "\n") {
		f := strings.Split(line, unitSep)
		switch {
		case f[0] == "app" && len(f) == 7:
			states[f[1]] = appState{path: f[2], healthy: f[3] == "0", note: f[4], handler: f[5], missing: f[6]}
		case f[0] == "retired" && len(f) == 3:
			retired[f[1]] = f[2]
		case strings.TrimSpace(line) != "":
			return nil, nil, fmt.Errorf("the backend of the apps module answered with a line that is no status: %q", line)
		}
	}
	return states, retired, nil
}

// fail reports an error of rigz itself, not of an app.
func (r *appsRun) fail(err error) int {
	fmt.Fprintf(r.e.stderr, "rigz: %v\n", err)
	return exit.Failed
}

// labels names what the apps are, for a heading: "Windows apps (winget.exe) and WSLg apps (.deb)".
func (r *appsRun) labels(list []apps.App) string {
	var out []string
	seen := map[string]bool{}
	for _, src := range apps.SourcesOf(r.s.system) {
		for _, a := range list {
			if a.Source == src.Name && !seen[src.Label] {
				seen[src.Label] = true
				out = append(out, src.Label)
			}
		}
	}
	if len(out) == 0 {
		return "desktop apps"
	}
	return strings.Join(out, " and ")
}

func (r *appsRun) noMatch() int {
	fmt.Fprintf(r.e.stderr, "❌ No matching apps found in %s (run 'rigz apps list' to see the apps)\n", r.cat.AppsFile)
	return exit.Failed
}

// appsReport is the answer of "list -j" and "check -j".
type appsReport struct {
	Apps    []appReport     `json:"apps"`
	Retired []retiredReport `json:"retired"`
	Summary struct {
		Total            int `json:"total"`
		Installed        int `json:"installed"`
		MissingRequired  int `json:"missing_required"`
		Unhealthy        int `json:"unhealthy"`
		RetiredInstalled int `json:"retired_installed"`
	} `json:"summary"`
}

type appReport struct {
	Key            string  `json:"key"`
	Source         string  `json:"source"`
	Package        string  `json:"package"`
	Bundle         string  `json:"bundle"`
	Category       string  `json:"category"`
	Tier           string  `json:"tier"`
	Description    string  `json:"description"`
	Installed      bool    `json:"installed"`
	Required       bool    `json:"required"`
	DefaultHandler *bool   `json:"default_handler"`
	Healthy        bool    `json:"healthy"`
	Note           *string `json:"note"`
}

type retiredReport struct {
	Key        string `json:"key"`
	Bundle     string `json:"bundle"`
	ReplacedBy string `json:"replaced_by"`
	Reason     string `json:"reason"`
	Installed  bool   `json:"installed"`
}

// report builds the answer of -j from the state of the apps.
func (r *appsRun) report(list []apps.App, f apps.Filter, states map[string]appState, retired map[string]string) appsReport {
	rep := appsReport{Apps: []appReport{}, Retired: []retiredReport{}}
	for _, a := range list {
		st := states[a.Key]
		row := appReport{Key: a.Key, Source: a.Source, Package: a.Package, Bundle: a.Bundle, Category: a.Category,
			Tier: a.Tier(), Description: a.Description, Installed: st.path != "", Required: f.Required(a), Healthy: st.path == "" || st.healthy}
		if st.handler == "true" || st.handler == "false" {
			v := st.handler == "true"
			row.DefaultHandler = &v
		}
		if note := strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(st.note), "["), "]"); note != "" {
			row.Note = &note
		}
		rep.Apps = append(rep.Apps, row)
		rep.Summary.Total++
		switch {
		case row.Installed && !row.Healthy:
			rep.Summary.Installed++
			rep.Summary.Unhealthy++
		case row.Installed:
			rep.Summary.Installed++
		case row.Required:
			rep.Summary.MissingRequired++
		}
	}
	for _, t := range r.cat.Retired {
		row := retiredReport{Key: t.Key, Bundle: t.Bundle, ReplacedBy: t.ReplacedBy, Reason: t.Reason, Installed: retired[t.Key] != ""}
		if row.Installed {
			rep.Summary.RetiredInstalled++
		}
		rep.Retired = append(rep.Retired, row)
	}
	return rep
}

func (r *appsRun) printJSON(rep appsReport) {
	data, _ := json.MarshalIndent(rep, "", "  ")
	fmt.Fprintln(r.e.stdout, string(data))
}

func (r *appsRun) list(f appsFlags) int {
	list := r.cat.Match(f.filter)
	if len(list) == 0 {
		return r.noMatch()
	}
	states, retired, err := r.status(list)
	if err != nil {
		return r.fail(err)
	}
	if f.json {
		r.printJSON(r.report(list, f.filter, states, retired))
		return exit.OK
	}
	out := r.e.stdout
	style := r.e.style(out)
	fmt.Fprintln(out, style.Bold(fmt.Sprintf("%-17s | %-13s | %-8s | %-30s | %-11s | %s", "NAME", "CATEGORY", "TIER", "SOURCE", "STATUS", "DESCRIPTION")))
	fmt.Fprintln(out, "------------------+---------------+----------+--------------------------------+-------------+------------------------------------------------")
	for _, a := range list {
		word, look := "missing", termtext.Yellow
		if states[a.Key].path != "" {
			word, look = "installed", termtext.Green
		}
		// The color codes take no room, so the word is padded before it gets its color.
		state := style.Paint(look, word) + strings.Repeat(" ", 11-len(word))
		fmt.Fprintf(out, "%-17s | %-13s | %-8s | %-30s | %s | %s\n", a.Key, termtext.Line(a.Category), a.Tier(), a.Source+":"+a.Package, state, termtext.Line(a.Description))
	}
	return exit.OK
}

// retiredLines warns about each retired app that is still installed, and
// counts them.
func (r *appsRun) retiredLines(retired map[string]string) int {
	found := 0
	for _, t := range r.cat.Retired {
		if retired[t.Key] == "" {
			continue
		}
		found++
		fmt.Fprintf(r.e.stderr, "  ⚠️   %-17s %-26s retired (%s) — replaced by %s; run: rigz apps uninstall -r\n", t.Key, termtext.Line(t.Bundle), termtext.Line(t.Reason), termtext.Line(t.ReplacedBy))
	}
	return found
}

func (r *appsRun) check(f appsFlags) int {
	list := r.cat.Match(f.filter)
	if len(list) == 0 {
		return r.noMatch()
	}
	states, retired, err := r.status(list)
	if err != nil {
		return r.fail(err)
	}
	if f.json {
		rep := r.report(list, f.filter, states, retired)
		r.printJSON(rep)
		if rep.Summary.MissingRequired > 0 || rep.Summary.RetiredInstalled > 0 || rep.Summary.Unhealthy > 0 {
			return exit.Failed
		}
		return exit.OK
	}
	out := r.e.stdout
	fmt.Fprintf(out, "==> Checking %s...\n", r.labels(list))
	installed, problems, optional := 0, 0, 0
	for _, a := range list {
		st := states[a.Key]
		switch {
		case st.path != "":
			note := st.note
			switch st.handler {
			case "unknown":
				note += " [default handler unknown — run: brew install duti]"
			case "true":
				note += " [default app for its file types]"
			case "false":
				note += fmt.Sprintf(" [not default for: %s — run: rigz apps install -k %s]", st.missing, a.Key)
			}
			if note != "" && !strings.HasPrefix(note, " ") {
				note = " " + note
			}
			mark := "✅"
			if st.healthy {
				installed++
			} else {
				// The app is there and its own check says that it will not work.
				mark = "❌"
				problems++
			}
			fmt.Fprintf(out, "  %s  %-17s %-26s (%s, %s)%s\n", mark, a.Key, a.Bundle, termtext.Line(a.Category), a.Tier(), termtext.Line(note))
		case f.filter.Required(a):
			fmt.Fprintf(out, "  ❌  %-17s %-26s missing (%s) — run: rigz apps install -k %s\n", a.Key, a.Bundle, a.Tier(), a.Key)
			problems++
		default:
			fmt.Fprintf(out, "  ℹ️  %-17s %-26s optional (not installed — run: rigz apps install -k %s)\n", a.Key, a.Bundle, a.Key)
			optional++
		}
	}
	if r.retiredLines(retired) > 0 {
		problems++
	}
	fmt.Fprintf(out, "\nSummary: %d/%d installed", installed, len(list))
	if optional > 0 {
		fmt.Fprintf(out, " (%d optional not installed)", optional)
	}
	if problems > 0 {
		fmt.Fprintf(out, " (%d problem(s) — run 'rigz apps install' for missing core apps and the fix a ❌ line names, 'rigz apps uninstall -r' for retired apps)\n", problems)
		return exit.Failed
	}
	fmt.Fprintln(out, " ✓")
	return exit.OK
}

// act runs install, uninstall or uninstall-retired in the backend and reads
// the exit code that it recorded for each app.
func (r *appsRun) act(verb string, f appsFlags, list []apps.App) (map[string]int, error) {
	results, err := os.CreateTemp("", "rigz-apps-results-*")
	if err != nil {
		return nil, err
	}
	results.Close()
	defer os.Remove(results.Name())
	extra := []string{"APPS_RESULTS=" + results.Name(), "APPS_FORCE=" + strconv.FormatBool(f.force), "APPS_DRY_RUN=" + strconv.FormatBool(f.dryRun)}
	if f.quit {
		extra = append(extra, "QUIT_RUNNING=true")
	}
	keys := make([]string, 0, len(list))
	for _, a := range list {
		keys = append(keys, a.Key)
	}
	argv, environ, err := r.backend(extra, verb, keys...)
	if err != nil {
		return nil, err
	}
	code, err := r.e.runAttached(argv, environ)
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(results.Name())
	if err != nil {
		return nil, err
	}
	codes := map[string]int{}
	for _, line := range strings.Split(string(data), "\n") {
		key, value, ok := strings.Cut(line, unitSep)
		if !ok {
			continue
		}
		n, err := strconv.Atoi(value)
		if err != nil {
			n = exit.Failed
		}
		codes[key] = n
	}
	if code != 0 {
		// The backend itself stopped; an app without a result did not finish.
		for _, key := range keys {
			if _, ok := codes[key]; !ok {
				codes[key] = exit.Failed
			}
		}
		if len(keys) == 0 {
			return codes, fmt.Errorf("the backend of the apps module ended with exit code %d", code)
		}
	}
	return codes, nil
}

// outcome sorts the apps by how their work ended: done, a person is needed,
// refused because the app runs, failed.
func outcome(list []string, codes map[string]int) (waiting, refused, failed []string) {
	for _, key := range list {
		switch codes[key] {
		case exit.OK:
		case exit.NeedsPerson:
			waiting = append(waiting, key)
		case exit.Refused:
			refused = append(refused, key)
		default:
			failed = append(failed, key)
		}
	}
	return
}

func keysOf(list []apps.App) []string {
	out := make([]string, 0, len(list))
	for _, a := range list {
		out = append(out, a.Key)
	}
	return out
}

func (r *appsRun) install(f appsFlags) int {
	var list []apps.App
	for _, a := range r.cat.Match(f.filter) {
		if f.filter.Required(a) {
			list = append(list, a)
		}
	}
	out := r.e.stdout
	if len(list) == 0 {
		fmt.Fprintln(r.e.stderr, "❌ No matching app found for filter (run 'rigz apps list' to see available apps).")
		return exit.Failed
	}
	fmt.Fprintf(out, "==> Installing %s...\n", r.labels(list))
	codes, err := r.act("install", f, list)
	if err != nil {
		return r.fail(err)
	}
	if _, retired, err := r.status(nil); err == nil {
		r.retiredLines(retired)
	}
	waiting, refused, failed := outcome(keysOf(list), codes)
	if len(refused) > 0 {
		fmt.Fprintf(out, "\n  ⏭️   Left alone because they are running: %s\n", strings.Join(refused, " "))
		fmt.Fprintln(out, "      Quit them and run the command again, or add -Q to let rigz quit them (unsaved work in them is lost).")
	}
	if len(waiting) > 0 {
		fmt.Fprintf(out, "\n  ⏭️   Deferred Mac App Store apps: %s\n", strings.Join(waiting, " "))
		fmt.Fprintln(out, "      They need a terminal (mas installs through sudo) and an App Store sign-in.")
		fmt.Fprintln(out, "      Sign in to the App Store, then run in a terminal: rigz apps install -s mas")
	}
	// A failure counts most, then an app that waits for a person, then one that runs.
	switch {
	case len(failed) > 0:
		return exit.Failed
	case len(waiting) > 0:
		return exit.NeedsPerson
	case len(refused) > 0:
		return exit.Refused
	}
	return exit.OK
}

func (r *appsRun) uninstall(f appsFlags) int {
	out := r.e.stdout
	named := f.filter.Category != "" || f.filter.Key != "" || f.filter.Source != ""
	if f.retired {
		if named {
			fmt.Fprintln(r.e.stderr, "❌ -r cannot be combined with -k, -C, or -s.")
			return exit.Usage
		}
		fmt.Fprintln(out, "==> Uninstalling retired apps...")
		codes, err := r.act("uninstall-retired", f, nil)
		if err != nil {
			return r.fail(err)
		}
		var keys []string
		for key := range codes {
			keys = append(keys, key)
		}
		sort.Strings(keys)
		return uninstallCode(outcome(keys, codes))
	}
	if !named {
		fmt.Fprintln(r.e.stderr, "❌ uninstall needs -k <app>, -C <category>, -s <source>, or -r; it never removes every app at once.")
		return exit.Usage
	}
	list := r.cat.Match(f.filter)
	if len(list) == 0 {
		fmt.Fprintln(r.e.stderr, "❌ No matching app found for filter (run 'rigz apps list' to see available apps).")
		return exit.Failed
	}
	fmt.Fprintf(out, "==> Uninstalling %s...\n", r.labels(list))
	codes, err := r.act("uninstall", f, list)
	if err != nil {
		return r.fail(err)
	}
	waiting, refused, failed := outcome(keysOf(list), codes)
	if len(refused) > 0 {
		fmt.Fprintf(out, "  ⏭️   Left alone because they are running: %s (quit them, or add -Q)\n", strings.Join(refused, " "))
	}
	return uninstallCode(waiting, refused, failed)
}

func uninstallCode(waiting, refused, failed []string) int {
	switch {
	case len(failed) > 0 || len(waiting) > 0:
		return exit.Failed
	case len(refused) > 0:
		return exit.Refused
	}
	return exit.OK
}

func (r *appsRun) validate(appsFlags) int {
	errOut := r.e.stderr
	problems := r.cat.Problems()
	if len(problems) == 0 {
		// The entries are sound, so they can be compared with what is around them.
		brewfile, err := os.ReadFile(r.paths.Brewfile)
		switch {
		case err == nil:
			problems = append(problems, r.cat.BrewfileProblems(string(brewfile))...)
		case !errors.Is(err, os.ErrNotExist):
			return r.fail(err)
		}
		var pairs []string
		refs := r.cat.HookRefs()
		for _, ref := range refs {
			pairs = append(pairs, ref[2]+":"+ref[1])
		}
		if len(pairs) > 0 {
			argv, environ, err := r.backend(nil, "hooks", pairs...)
			if err != nil {
				return r.fail(err)
			}
			out, code, err := r.e.runCapture(argv, environ)
			if err != nil || code != 0 {
				return r.fail(fmt.Errorf("the backend of the apps module could not list its hooks (exit code %d): %v", code, err))
			}
			missing := map[string]bool{}
			for _, line := range strings.Fields(string(out)) {
				missing[line] = true
			}
			for _, ref := range refs {
				if missing[ref[2]+":"+ref[1]] {
					problems = append(problems, fmt.Sprintf("%s: hook '%s' has no %s handler in modules/apps/lib/hooks.%s.sh", ref[0], ref[2], ref[1], r.s.system))
				}
			}
		}
		more, err := r.cat.ManifestProblems(r.paths.Manifest)
		if err != nil {
			return r.fail(err)
		}
		problems = append(problems, more...)
	}
	for _, p := range problems {
		fmt.Fprintf(errOut, "  ❌  %s\n", p)
	}
	if len(problems) > 0 {
		fmt.Fprintf(errOut, "❌ %s: %d problem(s)\n", r.cat.AppsFile, len(problems))
		return exit.Failed
	}
	fmt.Fprintf(r.e.stdout, "✅ %s valid (%d apps)\n", r.cat.AppsFile, len(r.cat.Apps))
	return exit.OK
}

func (r *appsRun) bundle(f appsFlags) int {
	out, file := r.e.stdout, r.paths.Brewfile
	if f.bundle != "generate" {
		file = r.brewfile
		if f.bundle == "left" || f.bundle == "prune" {
			// A dry run of the removal is the list of what would go.
			verb, extra := f.bundle, []string(nil)
			if f.dryRun {
				verb = "left"
			}
			if f.yes {
				extra = []string{"APPS_PRUNE_YES=1"}
			}
			argv, environ, err := r.backend(extra, "bundle", verb)
			if err != nil {
				return r.fail(err)
			}
			code, err := r.e.runAttached(argv, environ)
			if err != nil {
				return r.fail(err)
			}
			return code
		}
		if f.dryRun {
			fmt.Fprintf(out, "  [dry-run] %s\n", termtext.Line(termtext.Join("brew", "bundle", f.bundle, "--file="+file)))
			return exit.OK
		}
		argv, environ, err := r.backend(nil, "bundle", f.bundle)
		if err != nil {
			return r.fail(err)
		}
		code, err := r.e.runAttached(argv, environ)
		if err != nil {
			return r.fail(err)
		}
		return code
	}
	data, err := os.ReadFile(file)
	if err != nil {
		return r.fail(err)
	}
	rendered := r.cat.Render(string(data))
	switch {
	case rendered == string(data):
		fmt.Fprintf(out, "✅ %s already matches %s\n", termtext.Line(file), termtext.Line(r.cat.AppsFile))
	case f.dryRun:
		fmt.Fprintf(out, "  [dry-run] regenerate curated apps block in %s:\n%s\n%s\n%s\n", termtext.Line(file), apps.BlockBegin(r.s.system), r.cat.Block(), apps.BlockEnd)
	default:
		if err := os.WriteFile(file, []byte(rendered), 0o644); err != nil {
			return r.fail(err)
		}
		fmt.Fprintf(out, "✅ Regenerated curated apps block in %s\n", termtext.Line(file))
	}
	return exit.OK
}

// appsPaths are the files of the catalog: those of rigz, and the file of
// every enabled overlay module that has one (data/apps.<system>.json).
func appsPaths(e env, s *session) apps.Paths {
	p := apps.DefaultPaths(s.dir, s.system, e.getenv)
	for _, root := range s.roots[1:] {
		for _, m := range s.modules {
			if !m.Enabled || m.Source != root.Source {
				continue
			}
			file := filepath.Join(m.Dir, "data", overlay.AppsPrefix+s.system+".json")
			if _, err := os.Stat(file); err == nil {
				p.Extra = append(p.Extra, apps.Extra{Overlay: m.Source, File: file})
			}
		}
	}
	return p
}
