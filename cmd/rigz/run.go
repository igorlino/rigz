package main

import (
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

const runUsage = `Usage:
  rigz setup  [flags] [module or group ...]   install and configure
  rigz doctor [flags] [module or group ...]   report the state; change nothing
  rigz update [flags] [module or group ...]   upgrade what each module owns

Each command calls the hooks of every enabled module, in the order of what the
modules require. A word limits the run to one module, or to the modules of a group.

Flags:
  -n, --dry-run    setup, update: print what would change; change nothing
  -f, --fix        doctor: install and configure each module whose check failed
      --uninstall  setup: remove what the modules installed and configured
  -j, --json       Print the results as JSON; what the hooks print goes to stderr
  -v, --verbose    Print what every hook printed, not only that of a failure
  -q, --quiet      Print failures and the result only
  -h, --help       Print this help

Exit codes:
  0  every hook is ok
  1  a hook failed
  3  a step waits for a person (and no hook failed)
  5  a restart is needed (and nothing else is open)
`

// runFlags are the flags of setup, doctor and update.
type runFlags struct {
	dryRun, fix, uninstall, json, verbose, quiet, help bool
	words                                              []string
}

// parseRun reads the flags of an engine command. allowed names the flags of
// the command besides the ones that every engine command has.
func parseRun(command string, args []string, allowed ...string) (runFlags, error) {
	var f runFlags
	for _, a := range args {
		long := a
		switch a {
		case "-n":
			long = "--dry-run"
		case "-f":
			long = "--fix"
		case "-j":
			long = "--json"
		case "-v":
			long = "--verbose"
		case "-q":
			long = "--quiet"
		case "-h":
			long = "--help"
		}
		switch {
		case long == "--json":
			f.json = true
		case long == "--verbose":
			f.verbose = true
		case long == "--quiet":
			f.quiet = true
		case long == "--help":
			f.help = true
		case strings.HasPrefix(a, "-"):
			ok := false
			for _, name := range allowed {
				ok = ok || name == long
			}
			if !ok {
				return f, fmt.Errorf("rigz %s has no flag %s", command, a)
			}
			switch long {
			case "--dry-run":
				f.dryRun = true
			case "--fix":
				f.fix = true
			case "--uninstall":
				f.uninstall = true
			}
		default:
			f.words = append(f.words, a)
		}
	}
	return f, nil
}

// document is the JSON of a run.
type document struct {
	Schema  int             `json:"schema"`
	Command string          `json:"command"`
	Results []engine.Result `json:"results"`
	// Disabled lists the modules that did not take part, with the reason.
	Disabled []disabledModule `json:"disabled,omitempty"`
	// Rigz is the version of rigz itself, and a newer one; absent when nobody looked.
	Rigz *newerRigz `json:"rigz,omitempty"`
	Exit int        `json:"exit"`
}

type disabledModule struct {
	ID     string `json:"id"`
	Reason string `json:"reason"`
}

// hookRun is one run of setup, doctor or update.
type hookRun struct {
	e       env
	s       *session
	f       runFlags
	command string
	runner  *engine.Runner
	results []engine.Result
	// blocked holds the modules whose hook failed, so that the modules that require them are skipped.
	blocked map[string]bool
	// out is where the text for people goes: stdout, or stderr when stdout holds JSON.
	out io.Writer
	// print writes a result to out.
	print resultPrinter
	start time.Time
	// newer is set when the run looked for a newer rigz.
	newer *newerRigz
}

// newRun prepares a run. On an error it prints the reason and returns the exit code.
func newRun(e env, command string, f runFlags) (*hookRun, []module.Module, int) {
	// A run of hooks changes the machine: every file of every overlay is compared.
	s, code := openWith(e, true)
	if s == nil {
		return nil, nil, code
	}
	picked, err := s.pick(f.words)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return nil, nil, exit.Usage
	}
	bash, err := e.findBash()
	if err != nil {
		fmt.Fprint(e.stderr, "rigz: the hooks need bash 5, and this machine has none.\nInstall it: brew install bash\n")
		return nil, nil, exit.Refused
	}
	r := &hookRun{e: e, s: s, f: f, command: command, blocked: map[string]bool{}, out: e.stdout, start: e.now()}
	if f.json {
		// What the hooks print goes here too, so it is the terminal itself; the
		// results that rigz prints beside it were cleaned by the engine.
		r.out = e.stderr
		if e.rawStderr != nil {
			r.out = e.rawStderr
		}
	}
	r.print = resultPrinter{w: r.out, style: e.style(r.out), overlay: map[string]string{}}
	for _, m := range s.modules {
		if m.Source != registry.CoreSource {
			r.print.overlay[m.ID] = m.Source
		}
	}
	r.runner = &engine.Runner{
		Root: s.dir, StateDir: s.state, Bash: bash, Self: e.self,
		Environ: e.environ(), Enabled: s.enabled(), Stdin: e.stdin, DryRun: f.dryRun,
	}
	r.runner.Extra = append(r.runner.Extra, engine.ModuleVars(s.modules)...)
	// A hook reads the lists as a command does: without this, setup, doctor and
	// update would act on the lists of rigz alone.
	r.runner.ModuleEnv = func(m module.Module) []string { return s.listVars(e, m) }
	if f.verbose {
		r.runner.Extra = append(r.runner.Extra, "RIGZ_VERBOSE=1")
	}
	for _, o := range s.overlays {
		// An overlay that is left out is named by the notice of the session.
		if o.Dev && o.Reason == "" {
			fmt.Fprintf(r.out, "  ℹ️  The overlay %s is the folder of its author (%s): its content is not checked.\n", o.Name, o.Path)
		}
	}
	return r, picked, exit.OK
}

// rerun is the command that runs the hooks of one module again.
func (r *hookRun) rerun(m module.Module) string {
	return "rigz " + r.command + " " + m.ID
}

// live runs a hook that can change the machine. Its output goes to the terminal
// while it runs, because an install can take long and can ask a question. A
// module is skipped when a module it requires failed in this run.
func (r *hookRun) live(m module.Module, hook string) engine.Result {
	for _, need := range m.Requires {
		if r.blocked[need] {
			res := engine.Result{Module: m.ID, Hook: hook, Status: engine.Skipped, Message: need + " failed, and this module requires it", Fix: r.rerun(m)}
			r.blocked[m.ID] = true
			r.results = append(r.results, res)
			return res
		}
	}
	r.runner.Log = r.out
	if r.f.quiet {
		r.runner.Log = nil
	} else {
		fmt.Fprintf(r.out, "==> %s (%s)\n", m.ID, hook)
	}
	res := r.runner.Run(m, hook, r.rerun(m))
	if res.Status == engine.Failed {
		r.blocked[m.ID] = true
	}
	if !res.Good() && res.Status != engine.Skipped {
		// The output was kept only in a quiet run. That of a failure is the evidence.
		if res.Log != "" && res.Status == engine.Failed {
			fmt.Fprint(r.out, indent(res.Log))
		}
		r.print.result(res, true, "")
	}
	r.results = append(r.results, res)
	return res
}

// finish prints the summary or the JSON and returns the exit code of the run.
func (r *hookRun) finish(title string) int {
	code := engine.Exit(r.results)
	if r.f.json {
		doc := document{Schema: engine.Schema, Command: r.command, Results: r.results, Rigz: r.newer, Exit: code}
		if doc.Results == nil {
			doc.Results = []engine.Result{}
		}
		for _, m := range r.s.modules {
			if !m.Enabled && !m.OtherSystem {
				doc.Disabled = append(doc.Disabled, disabledModule{ID: m.ID, Reason: m.Reason})
			}
		}
		enc := json.NewEncoder(r.e.stdout)
		enc.SetIndent("", "  ")
		enc.SetEscapeHTML(false)
		_ = enc.Encode(doc)
		return code
	}
	summary(r.print, title, r.results, r.e.now().Sub(r.start))
	r.print.newer(r.newer, code == exit.Failed, "rigz "+r.command)
	return code
}

// marks are the signs of the results, the ones that the scripts print too.
var marks = map[engine.Status]string{
	engine.OK: "✅", engine.Changed: "⬆️ ", engine.Failed: "❌", engine.NeedsPerson: "⚠️ ",
	engine.NeedsRestart: "⚠️ ", engine.Skipped: "⏭️ ",
}

// resultPrinter prints the results of a run for a person.
type resultPrinter struct {
	w     io.Writer
	style termtext.Style
	// overlay has the name of the overlay of each module that is not of rigz.
	overlay map[string]string
}

// result prints one result as a line, with its details and its fix. A fix
// that is a command stands on a row of its own, so that a person can select
// the row and copy the command alone. more is the command that shows the
// output of the hook, when the output was left out.
func (p resultPrinter) result(res engine.Result, withHook bool, more string) {
	name := res.Module
	if withHook {
		name += " (" + res.Hook + ")"
	}
	text := res.Message
	switch {
	case text == "":
		text = string(res.Status)
	case !res.Good():
		text = string(res.Status) + ": " + text
	}
	inText := p.commandsIn
	if _, known := p.overlay[res.Module]; known {
		// As for a fix below: no color on a text that rigz does not vouch for.
		inText = func(text string) string { return text }
	}
	fmt.Fprintf(p.w, "  %s  %-16s %s\n", marks[res.Status], name, inText(text))
	for _, d := range res.Details {
		fmt.Fprintf(p.w, "        - %s\n", inText(d))
	}
	if res.Fix != "" && !res.Good() {
		from, known := p.overlay[res.Module]
		switch {
		case !engine.FixIsCommand(res.Fix):
			fmt.Fprintf(p.w, "        do: %s\n", res.Fix)
		case known && res.FixFromHook:
			// The text is from a repository that is not rigz: it is named, and it gets
			// no colors that would make it look like a command that rigz vouches for.
			fmt.Fprintf(p.w, "        run (from the overlay %s):\n          %s\n", termtext.Line(from), res.Fix)
		default:
			fmt.Fprintf(p.w, "        %s\n          %s\n", p.style.Bold("run:"), p.style.Command(res.Fix))
		}
	}
	if more != "" {
		fmt.Fprintf(p.w, "        %s\n", p.style.Dim("details:")+" "+p.style.Command(more))
	}
}

// adviceCommand finds a command that a line of text tells a person to run: it
// follows a colon, as in "(review and bump: rigz sbx build -u)", and ends at a
// semicolon, a parenthesis or the end of the line. A version after the name is
// a package that was upgraded: "upgraded: rigz 0.1.4 -> 0.2.0".
var adviceCommand = regexp.MustCompile(`: ((?:[A-Z_]+=[^ ;()]+ )*(?:rigz|sudo|winget\.exe) [a-z][^;()]*)`)

// commandsIn colors each command that the text tells a person to run.
func (p resultPrinter) commandsIn(text string) string {
	return adviceCommand.ReplaceAllStringFunc(text, func(m string) string {
		return ": " + p.style.Command(strings.TrimPrefix(m, ": "))
	})
}

// indent puts a log below the line of its module.
func indent(log string) string {
	var b strings.Builder
	for _, line := range strings.Split(strings.TrimRight(log, "\n"), "\n") {
		b.WriteString("      " + line + "\n")
	}
	return b.String()
}

// summary prints what a run of setup or update did: every result that is not
// a plain ok, then the counts.
func summary(p resultPrinter, title string, results []engine.Result, took time.Duration) {
	w := p.w
	secs := int(took.Seconds())
	fmt.Fprintf(w, "\n==> Summary (%dm%02ds)\n", secs/60, secs%60)
	counts := map[engine.Status]int{}
	for _, res := range results {
		counts[res.Status]++
		if res.Status != engine.OK || len(res.Details) > 0 {
			p.result(res, true, "")
		}
	}
	var parts []string
	for _, st := range []engine.Status{engine.OK, engine.Changed, engine.NeedsPerson, engine.NeedsRestart, engine.Skipped, engine.Failed} {
		if counts[st] > 0 {
			parts = append(parts, fmt.Sprintf("%d %s", counts[st], st))
		}
	}
	if len(parts) == 0 {
		parts = []string{"no hook ran"}
	}
	fmt.Fprintf(w, "  %s: %s.\n", title, strings.Join(parts, ", "))
}

// runSetup handles "rigz setup": the install hook, then the configure hook, of
// each module. With --uninstall it runs the uninstall hooks in the reverse order.
func runSetup(args []string, e env) int {
	f, err := parseRun("setup", args, "--dry-run", "--uninstall")
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n%s", err, runUsage)
		return exit.Usage
	}
	if f.help {
		fmt.Fprint(e.stdout, runUsage)
		return exit.OK
	}
	r, picked, code := newRun(e, "setup", f)
	if r == nil {
		return code
	}
	if f.uninstall {
		r.command = "setup --uninstall"
		stop, code := r.sudo(picked, module.Uninstall)
		if code != exit.OK {
			return code
		}
		defer stop()
		for i := len(picked) - 1; i >= 0; i-- {
			if picked[i].Has(module.Uninstall) {
				// The reverse order has no module that waits for a failed one.
				r.blocked = map[string]bool{}
				r.live(picked[i], module.Uninstall)
			}
		}
		return r.finish("Uninstall")
	}
	stop, code := r.sudo(picked, module.Install, module.Configure)
	if code != exit.OK {
		return code
	}
	defer stop()
	for _, m := range picked {
		if m.Has(module.Install) {
			if res := r.live(m, module.Install); res.Status == engine.Failed || res.Status == engine.Skipped && r.blocked[m.ID] {
				continue
			}
		}
		if m.Has(module.Configure) {
			r.live(m, module.Configure)
		}
	}
	return r.finish("Setup")
}

// runUpdate handles "rigz update": the update hook of each module.
func runUpdate(args []string, e env) int {
	f, err := parseRun("update", args, "--dry-run")
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n%s", err, runUsage)
		return exit.Usage
	}
	if f.help {
		fmt.Fprint(e.stdout, runUsage)
		return exit.OK
	}
	r, picked, code := newRun(e, "update", f)
	if r == nil {
		return code
	}
	install := findInstall(e)
	stop, code := r.sudo(picked, module.Update)
	if code != exit.OK {
		return code
	}
	defer stop()
	for _, m := range picked {
		if m.Has(module.Update) {
			r.live(m, module.Update)
		}
	}
	if !f.dryRun {
		namesAfterUpdate(e, r.s)
	}
	if !f.quiet || f.json {
		// A dry run changes nothing, also not what Homebrew knows.
		refresh := !f.dryRun && !homebrewIsFresh(r.results)
		if refresh && install.kind == installHomebrew {
			fmt.Fprintln(r.out, "==> Looking for a newer rigz...")
		}
		r.newer = install.newer(e, refresh, true)
	}
	return r.finish("Update")
}

// runDoctor handles "rigz doctor": the check hook of each module. A check
// changes nothing, so its output is kept and shown for a failure only, and a
// failed check does not skip the modules that require the module. With --fix
// the install and configure hooks run for a module whose check failed, and the
// check runs again.
func runDoctor(args []string, e env) int {
	f, err := parseRun("doctor", args, "--fix")
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n%s", err, runUsage)
		return exit.Usage
	}
	if f.help {
		fmt.Fprint(e.stdout, runUsage)
		return exit.OK
	}
	r, picked, code := newRun(e, "doctor", f)
	if r == nil {
		return code
	}
	stop := func() {}
	defer func() { stop() }()
	asked := false
	check := func(m module.Module) engine.Result {
		r.runner.Log = nil
		fix := "rigz doctor --fix " + m.ID
		if !m.Has(module.Install) && !m.Has(module.Configure) {
			fix = ""
		}
		res := r.runner.Run(m, module.Check, fix)
		if res.Status == engine.Failed && strings.HasPrefix(res.Message, "stopped after") {
			res.Fix = "rigz doctor " + m.ID
		}
		return res
	}
	for _, m := range picked {
		if !m.Has(module.Check) {
			continue
		}
		res := check(m)
		if !res.Good() && f.fix && (m.Has(module.Install) || m.Has(module.Configure)) {
			if !asked {
				// Only a fix can need root, and only for the modules that failed.
				asked = true
				var code int
				if stop, code = r.sudo(picked, module.Install, module.Configure); code != exit.OK {
					return code
				}
			}
			fixed := true
			r.command = "setup"
			for _, hook := range []string{module.Install, module.Configure} {
				if fixed && m.Has(hook) {
					fixed = r.live(m, hook).Status != engine.Failed
				}
			}
			r.command = "doctor"
			res = check(m)
		}
		r.results = append(r.results, res)
		if f.json || f.quiet && res.Good() {
			continue
		}
		// What a check printed is the evidence of a failure. For a step that waits
		// for a person or a restart, the message and the fix say it all, and the
		// output would bury them: it is one command away.
		show := res.Log != "" && (f.verbose || res.Status == engine.Failed)
		more := ""
		if res.Log != "" && !show && !res.Good() {
			more = "rigz doctor -v " + m.ID
		}
		r.print.result(res, false, more)
		if show {
			fmt.Fprint(r.out, indent(res.Log))
		}
	}
	if !f.quiet || f.json {
		// doctor reads what is on the machine: it asks no network for a version.
		r.newer = findInstall(e).newer(e, false, false)
	}
	if f.json {
		return r.finish("Doctor")
	}
	for _, m := range r.s.modules {
		if !m.Enabled && !m.OtherSystem && (len(f.words) == 0) {
			fmt.Fprintf(r.out, "  ⏸️   %-16s disabled: %s\n", m.ID, termtext.Line(m.Reason))
		}
	}
	code = engine.Exit(r.results)
	counts := map[engine.Status]int{}
	checks := 0
	for _, res := range r.results {
		if res.Hook == module.Check {
			counts[res.Status]++
			checks++
		}
	}
	var parts []string
	for st, n := range counts {
		parts = append(parts, fmt.Sprintf("%d %s", n, st))
	}
	sort.Strings(parts)
	switch {
	case checks == 0 && len(f.words) > 0:
		// A module of data, or of commands alone, has no check hook.
		fmt.Fprintf(r.out, "\nNothing to check: %s has no check hook (hooks/check.sh).\n", strings.Join(f.words, ", "))
	case checks == 0:
		fmt.Fprint(r.out, "\nNothing to check: no enabled module has a check hook.\n")
	case checks == 1:
		fmt.Fprintf(r.out, "\n1 module checked: %s.\n", strings.Join(parts, ", "))
	default:
		fmt.Fprintf(r.out, "\n%d modules checked: %s.\n", checks, strings.Join(parts, ", "))
	}
	if code != exit.OK && !f.fix {
		fmt.Fprintf(r.out, "Repair what rigz can repair: %s\n", r.print.style.Command("rigz doctor --fix"))
	}
	if r.newer != nil && r.newer.Error == "" {
		r.print.newer(r.newer, code == exit.Failed, "rigz doctor")
	}
	return code
}
