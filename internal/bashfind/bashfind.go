// Package bashfind finds a bash that the scripts can run on. They need bash 5,
// and macOS ships bash 3.2 as /bin/bash.
package bashfind

import (
	"errors"
	"os/exec"
	"strconv"
	"strings"
)

// MinMajor is the lowest major version of bash that the scripts run on.
const MinMajor = 5

// ErrNotFound means that no bash of the needed version is on the machine.
var ErrNotFound = errors.New("no bash 5 found")

// wellKnown lists where Homebrew puts bash, for a PATH that has /bin first.
var wellKnown = []string{
	"/opt/homebrew/bin/bash",
	"/usr/local/bin/bash",
	"/home/linuxbrew/.linuxbrew/bin/bash",
}

// Finder looks for bash. The fields are the outside world, so tests can replace it.
type Finder struct {
	Getenv   func(string) string
	LookPath func(string) (string, error)
	// Major returns the major version of the bash at the path.
	Major func(path string) (int, error)
}

// Default is the finder of the real machine.
func Default(getenv func(string) string) Finder {
	return Finder{Getenv: getenv, LookPath: exec.LookPath, Major: major}
}

// Find returns the first bash of the needed version: RIGZ_BASH when it is set,
// then bash on PATH, then the places of Homebrew.
func (f Finder) Find() (string, error) {
	if path := f.Getenv("RIGZ_BASH"); path != "" {
		// A set variable is an order, not a hint: no other bash is tried.
		if f.ok(path) {
			return path, nil
		}
		return "", ErrNotFound
	}
	var candidates []string
	if path, err := f.LookPath("bash"); err == nil {
		candidates = append(candidates, path)
	}
	candidates = append(candidates, wellKnown...)
	for _, path := range candidates {
		if f.ok(path) {
			return path, nil
		}
	}
	return "", ErrNotFound
}

func (f Finder) ok(path string) bool {
	v, err := f.Major(path)
	return err == nil && v >= MinMajor
}

func major(path string) (int, error) {
	out, err := exec.Command(path, "-c", `printf '%s' "${BASH_VERSINFO[0]}"`).Output()
	if err != nil {
		return 0, err
	}
	return strconv.Atoi(strings.TrimSpace(string(out)))
}
