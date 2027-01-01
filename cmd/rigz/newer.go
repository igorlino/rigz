package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/termtext"
)

// A hint that a newer rigz exists, at the end of "rigz update" and "rigz
// doctor". The binary looks itself, not a module: a module that broke is one
// of the reasons why rigz stays old. It is a hint and never a fault, so it
// changes no exit code.

// How rigz was installed decides who knows the newest version, and what a
// person does to get it.
type installKind int

const (
	// installUnknown is a build from a checkout: it has no release to compare with.
	installUnknown installKind = iota
	installHomebrew
	installRelease
	installContainer
)

const (
	formula        = "igorlino/tap/rigz"
	newestRelease  = "https://github.com/igorlino/rigz/releases/latest"
	releaseInstall = "https://github.com/igorlino/rigz/blob/main/docs/installation.md#the-binary-of-a-release"
	// The modules that run "brew update" in their update hook.
	homebrewModule = "apps"
)

// The dev container Feature makes this folder beside the binary. A variable, for the tests.
var featureDir = "/usr/local/share/rigz-feature"

// Time limits: a hint is not worth a long wait.
var (
	brewReadLimit   = 10 * time.Second
	brewUpdateLimit = 30 * time.Second
	releaseLimit    = 3 * time.Second
)

var (
	plainVersion = regexp.MustCompile(`^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$`)
	releasePath  = regexp.MustCompile(`^/igorlino/rigz/releases/tag/v([0-9.]+)$`)
)

// newerRigz is what the check found. It is the field "rigz" of the JSON of a run.
type newerRigz struct {
	// Version is the one that runs.
	Version string `json:"version"`
	// Installed is set when the run itself put a newer one in place.
	Installed string `json:"installed,omitempty"`
	Latest    string `json:"latest,omitempty"`
	Outdated  bool   `json:"outdated"`
	Fix       string `json:"fix,omitempty"`
	// Error says why the newest version is not known.
	Error string `json:"error,omitempty"`
}

// rigzInstall is how the running binary was installed.
type rigzInstall struct {
	kind    installKind
	version string
	// brew is the Homebrew that installed it.
	brew string
}

// findInstall reads how rigz was installed. Ask before the first hook: an
// upgrade of rigz during the run can remove the folder of the running binary.
func findInstall(e env) rigzInstall {
	in := rigzInstall{version: currentVersion()}
	if !plainVersion.MatchString(in.version) || e.getenv("RIGZ_UPDATE_CHECK") == "0" || e.getenv("CI") != "" {
		return in
	}
	self := e.self
	if real, err := filepath.EvalSymlinks(self); err == nil {
		self = real
	}
	if prefix, _, ok := strings.Cut(self, "/Cellar/rigz/"); ok {
		in.kind, in.brew = installHomebrew, filepath.Join(prefix, "bin", "brew")
		return in
	}
	in.kind = installRelease
	if _, err := os.Stat(featureDir); err == nil {
		in.kind = installContainer
	}
	return in
}

// newer looks for a newer rigz; nil when there is nothing to compare with.
// refresh says that Homebrew must fetch its formulas first. online says that
// the check can ask the network.
func (in rigzInstall) newer(e env, refresh, online bool) *newerRigz {
	n := &newerRigz{Version: in.version}
	var err error
	switch in.kind {
	case installHomebrew:
		if refresh && online {
			if _, err = brew(e, in.brew, brewUpdateLimit, "update", "--quiet"); err != nil {
				err = fmt.Errorf("brew update: %w", err)
			}
		}
		// What Homebrew knows already is still of use when it could not fetch.
		if rerr := n.askHomebrew(e, in.brew); rerr != nil {
			err = rerr
		}
	case installRelease, installContainer:
		if !online {
			return nil
		}
		if n.Latest, err = askRelease(e); err == nil && versionLess(n.Version, n.Latest) {
			n.Outdated = true
			n.Fix = "install the new file, as on this page: " + releaseInstall
			if in.kind == installContainer {
				n.Fix = "build the dev container again, without its cache"
			}
		}
	default:
		return nil
	}
	if err != nil && !n.Outdated && n.Installed == "" {
		n.Error = err.Error()
	}
	return n
}

// askHomebrew reads the version that "brew upgrade" can install. It makes no
// network call, so it knows what the last "brew update" fetched.
func (n *newerRigz) askHomebrew(e env, path string) error {
	out, err := brew(e, path, brewReadLimit, "info", "--json=v2", formula)
	if err != nil {
		return fmt.Errorf("brew info: %w", err)
	}
	var info struct {
		Formulae []struct {
			Versions struct {
				Stable string `json:"stable"`
			} `json:"versions"`
			Installed []struct {
				Version string `json:"version"`
			} `json:"installed"`
			Outdated bool `json:"outdated"`
			Pinned   bool `json:"pinned"`
		} `json:"formulae"`
	}
	if err := json.Unmarshal(out, &info); err != nil || len(info.Formulae) != 1 || !plainVersion.MatchString(info.Formulae[0].Versions.Stable) {
		return errors.New("brew info: the answer has no version of rigz")
	}
	f := info.Formulae[0]
	n.Latest = f.Versions.Stable
	for _, i := range f.Installed {
		// A formula that was built again has the version 1.2.3_1.
		v, _, _ := strings.Cut(i.Version, "_")
		if plainVersion.MatchString(v) && versionLess(n.Version, v) && (n.Installed == "" || versionLess(n.Installed, v)) {
			n.Installed = v
		}
	}
	if n.Outdated = f.Outdated && versionLess(n.Version, n.Latest) && n.Installed != n.Latest; n.Outdated {
		n.Fix = "brew update && brew upgrade " + formula
		if f.Pinned {
			n.Fix = "brew unpin " + formula + " && " + n.Fix
		}
	}
	return nil
}

// brew runs Homebrew without input and returns what it printed.
func brew(e env, path string, limit time.Duration, args ...string) ([]byte, error) {
	// brew is in a group of its own, so Ctrl-C reaches rigz alone: rigz stops brew and still prints
	// what the hooks did.
	asked, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, cancel := context.WithTimeout(asked, limit)
	defer cancel()
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Env = append(e.environ(), "HOMEBREW_NO_AUTO_UPDATE=1", "HOMEBREW_NO_ENV_HINTS=1", "HOMEBREW_NO_ANALYTICS_THIS_RUN=1")
	// A group of its own, so that the limit stops git too; TERM lets git remove its lock files.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM) }
	cmd.WaitDelay = 2 * time.Second
	out, err := cmd.Output()
	if asked.Err() != nil {
		return nil, errors.New("interrupted")
	}
	if ctx.Err() != nil {
		return nil, fmt.Errorf("stopped after %s", limit)
	}
	var failed *exec.ExitError
	if errors.As(err, &failed) {
		// The reason that brew wrote says more than its exit code; progress lines can stand before it.
		for _, line := range strings.Split(string(failed.Stderr), "\n") {
			if reason, ok := strings.CutPrefix(line, "Error: "); ok {
				err = errors.New(termtext.Line(reason))
				break
			}
		}
	}
	return out, err
}

// askRelease reads the newest release from the address that
// releases/latest leads to. The API of GitHub would count against a limit
// that the whole network of a person shares.
func askRelease(e env) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), releaseLimit)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, newestRelease, nil)
	if err != nil {
		return "", err
	}
	resp, err := e.httpClient.Do(req)
	if err != nil {
		return "", errors.New("github.com did not answer")
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusOK && resp.Request != nil && resp.Request.URL.Host == "github.com" {
		if m := releasePath.FindStringSubmatch(resp.Request.URL.Path); m != nil && plainVersion.MatchString(m[1]) {
			return m[1], nil
		}
	}
	return "", errors.New("github.com named no release")
}

// versionLess reports whether the plain version a is older than b, by number: 0.9.0 is older than 0.10.0.
func versionLess(a, b string) bool {
	x, y := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < len(x) && i < len(y); i++ {
		m, _ := strconv.Atoi(x[i])
		n, _ := strconv.Atoi(y[i])
		if m != n {
			return m < n
		}
	}
	return false
}

// homebrewIsStale reports whether the module that makes Homebrew fetch its
// formulas was in this run and broke, so that nobody knows if it fetched. A
// run of other modules fetches nothing for a hint: the person asked for those.
func homebrewIsStale(results []engine.Result) bool {
	for _, res := range results {
		if res.Module == homebrewModule {
			return res.Status == engine.Failed
		}
	}
	return false
}

// newer prints the hint for a person. failed says that a hook failed, and
// command is the run to repeat with the newer rigz.
func (p resultPrinter) newer(n *newerRigz, failed bool, command string) {
	if n == nil {
		return
	}
	switch {
	case n.Outdated:
		fmt.Fprintf(p.w, "\n  ⬆️   rigz %s -> %s is available\n", n.Version, n.Latest)
		if engine.FixIsCommand(n.Fix) {
			fmt.Fprintf(p.w, "        %s\n          %s\n", p.style.Bold("run:"), p.style.Command(n.Fix))
		} else {
			fmt.Fprintf(p.w, "        do: %s\n", n.Fix)
		}
		if failed {
			fmt.Fprintf(p.w, "        The newer rigz may fix a failure above: update it first, then run %s again.\n", p.style.Command(command))
		}
	case n.Installed != "":
		fmt.Fprintf(p.w, "\n  ⬆️   rigz %s is installed, and the next command runs it (this run was %s)\n", n.Installed, n.Version)
		if failed {
			fmt.Fprintf(p.w, "        It may fix a failure above: run %s again.\n", p.style.Command(command))
		}
	case n.Error != "":
		fmt.Fprintf(p.w, "\n  %s\n", p.style.Dim("Could not check for a newer rigz: "+n.Error))
	}
}
