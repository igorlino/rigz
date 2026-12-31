package main

import (
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/termtext"
)

// The sudo ticket of a run is renewed every minute, and for two hours at most:
// a run that hangs must not keep root open for ever.
const (
	ticketEvery = time.Minute
	ticketLimit = 2 * time.Hour
)

// approvedVar is set for the hooks of a run after the person agreed that the
// modules of a checkout may run commands as root.
const approvedVar = "RIGZ_ELEVATION_APPROVED"

const stepUsage = `Usage:
  rigz step --elevated -- <program> [args ...]
  rigz step --ready

Run one command as root, or say whether one can run now without a password
prompt (exit 0) or not (exit 3). Scripts call this through run_elevated (lib/engine.sh);
no script calls sudo. The module of the script must have a command with the
tag needs-sudo, and the arguments are passed as a list, never as a shell string.
`

// sudo prepares the root rights of a run, before its first hook: it asks for
// the password once when a module of the run can ask for root, and keeps the
// ticket fresh until stop is called. With the modules of a checkout it asks
// first whether they may run as root at all. It returns an exit code other
// than 0 when the person said no.
func (r *hookRun) sudo(picked []module.Module, hooks ...string) (func(), int) {
	stop := func() {}
	var ids []string
	for _, m := range picked {
		if !m.Sudo {
			continue
		}
		for _, hook := range hooks {
			if m.Has(hook) {
				ids = append(ids, m.ID)
				break
			}
		}
	}
	if len(ids) == 0 || r.f.dryRun {
		return stop, exit.OK
	}
	names := strings.Join(ids, ", ")
	if r.s.from == fromCheckout && r.e.getenv(approvedVar) != "1" {
		if !interactive(r.e) {
			// Nobody can agree here. Each elevated command then stops with exit 3 by itself.
			return stop, exit.OK
		}
		if !ask(r.e, fmt.Sprintf("The modules come from the checkout %s, and these can run commands as root: %s. Continue?", r.s.dir, names)) {
			fmt.Fprintln(r.e.stderr, "rigz: stopped, nothing was changed.")
			return stop, exit.Refused
		}
	}
	r.runner.Extra = append(r.runner.Extra, approvedVar+"=1")
	if r.e.runQuiet("sudo", "-n", "true") != nil {
		if !interactive(r.e) {
			fmt.Fprintf(r.out, "  ℹ️  %s need sudo, and nobody can type the password here: their root steps wait for a person.\n", names)
			return stop, exit.OK
		}
		fmt.Fprintf(r.out, "==> %s need sudo: authenticate now, so that the rest of the run needs no one.\n", names)
		if code, err := r.e.runAttached([]string{"sudo", "-v"}, r.e.environ()); err != nil || code != 0 {
			fmt.Fprintf(r.out, "  ⚠️  sudo was not granted: the root steps of %s wait for a person.\n", names)
			return stop, exit.OK
		}
	}
	done := make(chan struct{})
	go func() {
		end := time.After(ticketLimit)
		tick := time.NewTicker(ticketEvery)
		defer tick.Stop()
		for {
			select {
			case <-done:
				return
			case <-end:
				return
			case <-tick.C:
				if r.e.runQuiet("sudo", "-n", "-v") != nil {
					return
				}
			}
		}
	}()
	return func() { close(done) }, exit.OK
}

// runStep handles "rigz step --elevated -- <program> [args]": one command as
// root, for the module that RIGZ_MODULE_ID names.
func runStep(args []string, e env) int {
	if len(args) == 1 && (args[0] == "-h" || args[0] == "--help") {
		fmt.Fprint(e.stdout, stepUsage)
		return exit.OK
	}
	if len(args) == 1 && args[0] == "--ready" {
		// A script asks whether a command can run as root without a prompt.
		if e.runQuiet("sudo", "-n", "true") != nil {
			return exit.NeedsPerson
		}
		return exit.OK
	}
	if len(args) < 3 || args[0] != "--elevated" || args[1] != "--" {
		fmt.Fprint(e.stderr, "rigz: step takes --elevated, then --, then the command.\n"+stepUsage)
		return exit.Usage
	}
	command := args[2:]
	shown := shownCommand(command)
	// A command as root: every file of every overlay is compared first.
	s, code := openWith(e, true)
	if s == nil {
		return code
	}
	id := e.getenv("RIGZ_MODULE_ID")
	m, ok := module.Find(s.modules, id)
	switch {
	case id == "":
		fmt.Fprintln(e.stderr, "rigz: step runs for a script of a module, and RIGZ_MODULE_ID is not set.")
		return exit.Refused
	case !ok || !m.Enabled:
		fmt.Fprintf(e.stderr, "rigz: %q is not an enabled module, so it runs nothing as root.\n", id)
		return exit.Refused
	case !m.Sudo:
		fmt.Fprintf(e.stderr, "rigz: the module %s has no command with the tag %s, so it runs nothing as root: %s\n", id, module.SudoTag, shown)
		return exit.Refused
	}
	if e.getenv("RIGZ_DRY_RUN") == "1" {
		fmt.Fprintf(e.stdout, "would run as root: %s\n", shown)
		return exit.OK
	}
	if s.from == fromCheckout && e.getenv(approvedVar) != "1" {
		if !interactive(e) {
			fmt.Fprintf(e.stderr, "rigz: %s wants to run as root from the checkout %s: %s\nRun it in a terminal, or set %s=1 when you trust the checkout.\n", id, s.dir, shown, approvedVar)
			return exit.NeedsPerson
		}
		if !ask(e, fmt.Sprintf("%s wants to run as root from the checkout %s: %s. Run it?", id, s.dir, shown)) {
			return exit.Refused
		}
	}
	argv := append([]string{"sudo", "-n", "--"}, command...)
	if e.runQuiet("sudo", "-n", "true") != nil {
		if !interactive(e) {
			fmt.Fprintf(e.stderr, "rigz: %s needs root, and nobody can type the password here: %s\nRun the command of rigz again in a terminal.\n", id, shown)
			return exit.NeedsPerson
		}
		fmt.Fprintf(e.stderr, "rigz: %s runs as root: %s\n", id, shown)
		argv = append([]string{"sudo", "--"}, command...)
	}
	code, err := e.runAttached(argv, e.environ())
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: cannot run sudo: %v\n", err)
		return exit.Failed
	}
	return code
}

// shownCommand is the command as a person reads it before it runs as root:
// each argument as a shell would need it, so that an argument with a space is
// one argument on the screen too. An argument that cannot be shown as it is,
// with a line end or a control character, is shown in the quotes of Go, with
// each such character written out.
func shownCommand(command []string) string {
	shown := make([]string, len(command))
	for i, arg := range command {
		if termtext.IsClean(arg) {
			shown[i] = termtext.Quote(arg)
		} else {
			shown[i] = strconv.QuoteToASCII(arg)
		}
	}
	return strings.Join(shown, " ")
}
