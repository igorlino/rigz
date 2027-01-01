// Command rigz sets up and maintains a developer machine on macOS, Linux and WSL2.
// docs/design.md describes the design; this file is the entry point only.
package main

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"

	"github.com/igorlino/rigz"
	"github.com/igorlino/rigz/internal/bashfind"
	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/fetch"
	"github.com/igorlino/rigz/internal/gen"
	"github.com/igorlino/termtext"
)

const usage = `rigz sets up and maintains a developer machine on macOS, Linux and WSL2.

Usage:
  rigz <command> [flags]          a command without a group, such as doctor
  rigz <group> <command> [flags]  a command of a group
  rigz <group>                    list the commands of a group
  rigz help [group] [command]     the commands, a group or one command with its examples
  rigz migrate [-n]               move a machine from the old tool (tz) to rigz
  rigz module <command>           list, enable, disable or remove a module
  rigz overlay <command>          add, list, update or remove an overlay: modules that are not part of rigz
  rigz pkg <command>              fetch a pinned download, or list the pinned downloads
  rigz shell init zsh [--time]    print what the startup file of zsh evaluates
  rigz shell init bash            print what the startup file of bash evaluates: the completion

Flags:
  -h, --help     Print this help
      --version  Print the version

rigz runs the modules that the binary holds. To work on rigz itself,
set RIGZ_ROOT to a checkout of the repository.

Exit codes:
  0  done, or nothing to do
  1  failed
  2  wrong usage: unknown command or flag
  3  a person is needed: a sign-in, a terminal, a confirmation
  4  refused, the state does not allow it
  5  done, and a restart is needed
`

// env holds what a command needs from the outside world, so tests can replace it.
type env struct {
	stdout, stderr io.Writer
	// rawStderr is standard error as it is, where stderr cleans what rigz
	// writes; nil when stderr is that already. A hook writes to it, because a
	// hook needs the terminal itself for its colors and its progress lines.
	rawStderr io.Writer
	stdin     io.Reader
	getenv    func(string) string
	environ   func() []string
	// core holds the files of the binary: the modules, the library and the
	// bootstrap scripts. Without RIGZ_ROOT, rigz unpacks and runs these.
	core fs.FS
	now  func() time.Time
	// findBash returns a bash that the scripts can run on.
	findBash func() (string, error)
	// exec replaces this process with the program. It returns only on an error.
	exec func(path string, argv, environ []string) error
	// runQuiet runs a program without input or output, and returns errNoProgram
	// when the machine does not have it.
	runQuiet func(name string, args ...string) error
	// lookPath finds a program on PATH; chdir changes the working directory.
	lookPath func(name string) (string, error)
	chdir    func(dir string) error
	// self is the path of this binary, for a script that calls rigz.
	self string
	// isTerminal reports whether a person can read a question and type the answer.
	isTerminal func() bool
	// runAttached runs a program on the terminal of rigz and returns its exit code.
	runAttached func(argv, environ []string) (int, error)
	// runCapture runs a program and returns what it printed and its exit code.
	// Its error output goes to that of rigz.
	runCapture func(argv, environ []string) ([]byte, int, error)
	// euid is the user that rigz runs as; 0 is root.
	euid func() int
	// httpClient downloads the pinned files of "rigz pkg".
	httpClient fetch.Client
}

// errNoProgram means that a program rigz wanted to run is not on this machine.
var errNoProgram = errors.New("program not found")

func runQuiet(name string, args ...string) error {
	path, err := exec.LookPath(name)
	if err != nil {
		return errNoProgram
	}
	return exec.Command(path, args...).Run()
}

// runAttached runs a program with the input and the output of rigz.
func runAttached(argv, environ []string) (int, error) {
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr, cmd.Env = os.Stdin, os.Stdout, os.Stderr, environ
	err := cmd.Run()
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) {
		return exitErr.ExitCode(), nil
	}
	return 0, err
}

// isTerminal reports whether the input and the output are a terminal.
func runCapture(argv, environ []string) ([]byte, int, error) {
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Env = environ
	cmd.Stderr = os.Stderr
	out, err := cmd.Output()
	var failed *exec.ExitError
	if errors.As(err, &failed) {
		return out, failed.ExitCode(), nil
	}
	return out, 0, err
}

// style is how text for w is styled: with color when w is a terminal and
// NO_COLOR is not set. It asks about the writer that the text goes to, so the
// text for people keeps its color when standard output holds JSON.
func (e env) style(w io.Writer) termtext.Style {
	return rigzStyle(termtext.ColorEnabled(w) && e.getenv("NO_COLOR") == "" && e.getenv("TERM") != "dumb")
}

// rigzStyle colors the words of a command too, where the palette of termtext
// colors only its flags: a command without a flag, such as "rigz update apps",
// would look like the text around it. An operator such as && stays plain, so
// that it separates two commands.
func rigzStyle(color bool) termtext.Style {
	palette := termtext.DefaultPalette()
	palette.Command = termtext.Green
	palette.Assignment = termtext.Magenta
	return termtext.NewStyle(color).WithPalette(palette)
}

func isTerminal() bool {
	for _, f := range []*os.File{os.Stdin, os.Stdout} {
		info, err := f.Stat()
		if err != nil || info.Mode()&os.ModeCharDevice == 0 {
			return false
		}
	}
	return true
}

func main() {
	self, err := os.Executable()
	if err != nil {
		self = "rigz"
	}
	os.Exit(run(os.Args[1:], env{
		stdout: os.Stdout,
		// A message of rigz can repeat a name, a path or an argument that it did
		// not write, so every message is cleaned on its way out.
		stderr:      termtext.NewWriter(os.Stderr),
		rawStderr:   os.Stderr,
		stdin:       os.Stdin,
		self:        self,
		isTerminal:  isTerminal,
		runAttached: runAttached,
		runCapture:  runCapture,
		euid:        os.Geteuid,
		getenv:      os.Getenv,
		environ:     os.Environ,
		core:        rigz.Core,
		now:         time.Now,
		findBash:    bashfind.Default(os.Getenv).Find,
		exec:        syscall.Exec,
		runQuiet:    runQuiet,
		lookPath:    exec.LookPath,
		chdir:       os.Chdir,
		httpClient:  fetch.NewClient(),
	}))
}

func run(args []string, e env) int {
	if len(args) == 0 {
		// Asking for nothing is not a mistake: a post-install check that runs
		// the binary without arguments must see success. With justz the answer
		// is the page of the help, as a bare name of a justz project gives it;
		// when that page cannot be shown, the usage is.
		if _, err := e.lookPath("justz"); err == nil {
			if _, _, _, err := root(e); err == nil {
				quiet := e
				quiet.stderr = io.Discard
				if runHelp(nil, quiet) == exit.OK {
					return exit.OK
				}
			}
		}
		return printHelp(e)
	}
	switch args[0] {
	case "-h", "--help":
		return printHelp(e)
	case "help":
		return runHelp(args[1:], e)
	case "--version":
		fmt.Fprintln(e.stdout, "rigz "+currentVersion())
		return exit.OK
	}
	if e.euid() == 0 {
		// docs/security.md, "Root": no script runs as root. rigz asks for sudo
		// itself, for the one command that needs it.
		fmt.Fprintln(e.stderr, "rigz: do not run rigz as root or with sudo. It asks for the password itself, for the one command that needs it.")
		return exit.Refused
	}
	if args[0] != "shell" && args[0] != "step" {
		// docs/migrate.md: an old name is still
		// read. The start of a shell and a step of a run stay quiet.
		if _, old := engine.OldEnv(e.environ()); len(old) > 0 {
			for _, name := range old {
				fmt.Fprintf(e.stderr, "rigz: %s is the name of the old tool and is still read; set %s%s in its place.\n", name, engine.NewPrefix, strings.TrimPrefix(name, engine.OldPrefix))
			}
		}
	}
	switch args[0] {
	case "shell":
		return runShell(args[1:], e)
	case "module":
		return runModule(args[1:], e)
	case "migrate":
		return runMigrate(args[1:], e)
	case "overlay":
		return runOverlay(args[1:], e)
	case "step":
		return runStep(args[1:], e)
	case "pkg":
		return runPkg(args[1:], e)
	case "__complete":
		return runComplete(args[1:], e)
	case gen.RefreshCommand:
		return runRefreshNames(e)
	}
	return dispatch(args, e)
}
