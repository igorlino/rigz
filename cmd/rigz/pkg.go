package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"strings"

	"github.com/igorlino/rigz/internal/apps"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/fetch"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/platform"
	"github.com/igorlino/termtext"
)

const pkgUsage = `rigz pkg is the package engine: what a module downloads comes through it.

Usage:
  rigz pkg fetch <id> [-m <module>]    download a pinned file, check its sha256, print its path
  rigz pkg version <id> [-m <module>]  print the pinned version of a download
  rigz pkg list                        list the pinned downloads of the enabled modules

A module pins its downloads in data/downloads.json: a version, and an address and a
sha256 for each system and architecture. A script of a module names only the id; the
module comes from RIGZ_MODULE_ID, which rigz sets for every script.

A file that does not match its sha256 is deleted, and the command fails.
`

// cacheDir is where rigz keeps what can be downloaded again: ~/.cache/rigz, or
// the place that XDG_CACHE_HOME moves it to.
func cacheDir(getenv func(string) string) (string, error) {
	if dir := getenv("XDG_CACHE_HOME"); filepath.IsAbs(dir) {
		return filepath.Join(dir, "rigz"), nil
	}
	home := getenv("HOME")
	if !filepath.IsAbs(home) {
		return "", errors.New("HOME is not set, so rigz has no place for its downloads")
	}
	return filepath.Join(home, ".cache", "rigz"), nil
}

// runPkg is "rigz pkg".
func runPkg(args []string, e env) int {
	if len(args) == 0 || args[0] == "-h" || args[0] == "--help" {
		fmt.Fprint(e.stdout, pkgUsage)
		return exit.OK
	}
	switch args[0] {
	case "fetch", "version":
		return runPkgOne(args[0], args[1:], e)
	case "list":
		if len(args) > 1 {
			fmt.Fprintf(e.stderr, "rigz: pkg list takes no argument\n")
			return exit.Usage
		}
		return runPkgList(e)
	}
	fmt.Fprintf(e.stderr, "rigz: unknown command %q of pkg\nRun 'rigz pkg --help' for the usage.\n", args[0])
	return exit.Usage
}

// pinned finds one download of a module of this session.
func pinned(e env, s *session, moduleID, id string) (fetch.Download, int) {
	m, ok := module.Find(s.modules, moduleID)
	if !ok {
		fmt.Fprintf(e.stderr, "rigz: unknown module %q\n", moduleID)
		return fetch.Download{}, exit.Usage
	}
	set, err := fetch.Load(filepath.Join(m.Dir, "data", fetch.FileName))
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return fetch.Download{}, exit.Failed
	}
	d, ok := set.Downloads[id]
	if !ok && m.ID == appsGroup {
		// The catalog of the apps module pins the file of an app in its entry.
		if cat, err := apps.Load(appsPaths(e, s), s.system); err == nil {
			if a, found := cat.Find(id); found && a.Download != nil {
				d, ok = *a.Download, true
			}
		}
	}
	if !ok {
		fmt.Fprintf(e.stderr, "rigz: the module %s pins no download %q (it has: %s)\n", m.ID, id, strings.Join(set.IDs(), ", "))
		return fetch.Download{}, exit.Usage
	}
	// A download with a fault is never fetched, so a bad pin fails here and not
	// only in the check of the repository.
	problems := d.Problems(id)
	if !termtext.IsClean(d.Version) || strings.ContainsRune(d.Version, ' ') {
		// A script reads the version as one word, and it is printed.
		problems = append(problems, fmt.Sprintf("the version %q is not one plain word", d.Version))
	}
	if len(problems) > 0 {
		fmt.Fprintf(e.stderr, "rigz: the download %s of the module %s is not valid:\n  %s\n", id, m.ID, strings.Join(problems, "\n  "))
		return fetch.Download{}, exit.Failed
	}
	return d, exit.OK
}

func runPkgOne(command string, args []string, e env) int {
	moduleID, id := e.getenv("RIGZ_MODULE_ID"), ""
	for i := 0; i < len(args); i++ {
		switch a := args[i]; {
		case a == "-m" || a == "--module":
			if i+1 >= len(args) {
				fmt.Fprintf(e.stderr, "rigz: %s needs a module id\n", a)
				return exit.Usage
			}
			i++
			moduleID = args[i]
		case strings.HasPrefix(a, "-"):
			fmt.Fprintf(e.stderr, "rigz: unknown flag %q of pkg %s\n", a, command)
			return exit.Usage
		case id == "":
			id = a
		default:
			fmt.Fprintf(e.stderr, "rigz: pkg %s takes one id\n", command)
			return exit.Usage
		}
	}
	if id == "" || moduleID == "" {
		fmt.Fprintf(e.stderr, "rigz: usage: rigz pkg %s <id> -m <module>\n", command)
		return exit.Usage
	}
	s, code := open(e)
	if s == nil {
		return code
	}
	d, code := pinned(e, s, moduleID, id)
	if code != exit.OK {
		return code
	}
	if command == "version" {
		fmt.Fprintln(e.stdout, d.Version)
		return exit.OK
	}
	arch := platform.Arch(e.getenv)
	f, ok := d.For(s.system, arch)
	if !ok {
		fmt.Fprintf(e.stderr, "rigz: the download %s of the module %s has no file for %s/%s\n", id, moduleID, s.system, arch)
		return exit.Refused
	}
	cache, err := cacheDir(e.getenv)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Refused
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	path, err := fetch.Get(ctx, e.httpClient, cache, f)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %s %s was not downloaded: %v\n", id, d.Version, err)
		return exit.Failed
	}
	fmt.Fprintln(e.stdout, path)
	return exit.OK
}

func runPkgList(e env) int {
	s, code := open(e)
	if s == nil {
		return code
	}
	rc := exit.OK
	for _, m := range s.modules {
		if !m.Enabled {
			continue
		}
		set, err := fetch.Load(filepath.Join(m.Dir, "data", fetch.FileName))
		if err != nil {
			fmt.Fprintf(e.stderr, "rigz: %v\n", err)
			rc = exit.Failed
			continue
		}
		for _, id := range set.IDs() {
			d := set.Downloads[id]
			keys := make([]string, 0, len(d.Files))
			for _, system := range append([]string{fetch.Any}, fetch.Systems...) {
				for _, arch := range append([]string{""}, fetch.Arches...) {
					key := strings.TrimSuffix(system+"/"+arch, "/")
					if _, ok := d.Files[key]; ok {
						keys = append(keys, key)
					}
				}
			}
			fmt.Fprintf(e.stdout, "%-14s %-18s %-42s %s\n", m.ID, termtext.Line(id), termtext.Line(d.Version), termtext.Line(strings.Join(keys, " ")))
		}
	}
	return rc
}
