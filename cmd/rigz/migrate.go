package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/igorlino/rigz/internal/config"
	"github.com/igorlino/rigz/internal/engine"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/migrate"
	"github.com/igorlino/rigz/internal/module"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

const migrateUsage = `rigz migrate moves a machine from the old tool (tz) to rigz.

Usage:
  rigz migrate [flags]

It copies the configuration and the state of the old tool to the folders of
rigz, takes the lines of the old tool out of ~/.zshrc and writes the block of
rigz, and puts the shims of rigz in the place of the old ones. tz and tzh then
run rigz: as a shim of justz on files of rigz where justz is installed, so that
a bare command name works as before, and as plain scripts where it is not. It deletes nothing: an old folder stays, and a file that is replaced
is first copied to the state folder of rigz. A second run changes nothing.

Flags:
  -n, --dry-run  Print what would be done, and change nothing
  -y, --yes      Do not ask before the changes
  -j, --json     Print the items as JSON (with -n, or after the run)
  -h, --help     Print this help
`

// xdg is a folder of the old tool or of rigz below an XDG folder.
func xdg(getenv func(string) string, variable, fallback, name string) string {
	if dir := getenv(variable); filepath.IsAbs(dir) {
		return filepath.Join(dir, name)
	}
	return filepath.Join(getenv("HOME"), filepath.FromSlash(fallback), name)
}

// migratePlaces are the folders and files of a migration. RIGZ_SHIM_DIR and
// RIGZ_ZSHRC move the shim folder and the startup file, as for lib/shell-setup.sh.
func migratePlaces(e env, state string) migrate.Places {
	home := e.getenv("HOME")
	shims := filepath.Join(home, ".local", "bin")
	if dir := e.getenv("RIGZ_SHIM_DIR"); dir != "" {
		shims = dir
	}
	startup := filepath.Join(home, ".zshrc")
	if file := e.getenv("RIGZ_ZSHRC"); file != "" {
		startup = file
	}
	// The old name as a shim that rigz asked justz for is no file of the old
	// tool, though its text is the same.
	var ours []string
	if owner, recorded := loadNames(state)[migrate.OldName]; recorded && owner == "" {
		ours = []string{migrate.OldName, migrate.OldName + registry.HelpSuffix}
	}
	return migrate.Places{
		OwnShims:  ours,
		OldConfig: xdg(e.getenv, "XDG_CONFIG_HOME", ".config", migrate.OldName),
		NewConfig: xdg(e.getenv, "XDG_CONFIG_HOME", ".config", "rigz"),
		OldState:  xdg(e.getenv, "XDG_STATE_HOME", ".local/state", migrate.OldName),
		NewState:  state,
		OldCache:  xdg(e.getenv, "XDG_CACHE_HOME", ".cache", migrate.OldName),
		ShimDir:   shims,
		Startup:   startup,
		Skills:    []string{filepath.Join(home, ".agents", "skills"), filepath.Join(home, ".claude", "skills")},
		Kept:      filepath.Join(state, "changed", e.now().UTC().Format("20060102T150405Z"), "migrate"),
	}
}

// runMigrate handles "rigz migrate".
func runMigrate(args []string, e env) int {
	var dry, yes, asJSON bool
	for _, a := range args {
		switch a {
		case "-n", "--dry-run":
			dry = true
		case "-y", "--yes":
			yes = true
		case "-j", "--json":
			asJSON = true
		case "-h", "--help":
			fmt.Fprint(e.stdout, migrateUsage)
			return exit.OK
		default:
			fmt.Fprintf(e.stderr, "rigz: migrate does not know %q.\n\n%s", a, migrateUsage)
			return exit.Usage
		}
	}
	if _, err := config.Dir(e.getenv); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	s, code := open(e)
	if code != exit.OK {
		return code
	}
	p := migratePlaces(e, s.state)
	_, old := engine.OldEnv(e.environ())
	items, err := migrate.Find(p, old, func(name string) string {
		return engine.NewPrefix + strings.TrimPrefix(name, engine.OldPrefix)
	})
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	items = append(items, oldListEntry(e, p, items)...)
	todo := migrate.Todo(items)

	if dry || todo == 0 {
		return migrateReport(e, items, asJSON, dry, todo)
	}
	if !asJSON {
		migratePrint(e, items, false)
	}
	question := fmt.Sprintf("Do these %d changes? A replaced file is kept in %s.", todo, p.Kept)
	if code := confirm(e, yes, question); code != exit.OK {
		return code
	}
	if err := migrate.Apply(p, items); err != nil {
		fmt.Fprintf(e.stderr, "rigz: the migration stopped: %v\nWhat was done stays; run rigz migrate again after the fix.\n", err)
		return exit.Failed
	}

	// The block and the shims of rigz, when the old ones went. One place
	// knows their text: lib/shell-setup.sh.
	var steps []string
	for _, item := range items {
		if !item.Done || item.Action != migrate.ActReplace {
			continue
		}
		switch {
		case item.Kind == migrate.KindStartup:
			steps = append(steps, "shell_block_install")
		case item.Kind == migrate.KindShim && (strings.HasSuffix(item.From, "/tz") || strings.HasSuffix(item.From, "/tzh")):
			steps = append(steps, "shell_old_names_install")
		case item.Kind == migrate.KindShim:
			steps = append(steps, "shell_shims_install")
		}
	}
	if steps = unique(steps); len(steps) > 0 {
		core, ok := module.Find(s.modules, registry.CoreGroup)
		bash, err := e.findBash()
		if !ok || err != nil {
			fmt.Fprintln(e.stderr, "rigz: the old lines and shims are gone, but the new ones could not be written. Run: rigz setup core ai-launchers")
			return exit.Failed
		}
		script := `source "$RIGZ_LIB/shell-setup.sh"; rc=0; for step in "$@"; do "$step" || rc=1; done; exit "$rc"`
		if asJSON {
			// Standard output holds the JSON alone: what the steps print is for people.
			script = "exec 1>&2; " + script
		}
		argv := append([]string{bash, "-c", script, "rigz-migrate"}, steps...)
		if code, err := e.runAttached(argv, s.scriptEnv(e, core)); err != nil || code != 0 {
			// A file of the person in the place of a shim is not a fault of the
			// migration: it is kept, and rigz doctor names it until it is moved.
			fmt.Fprintln(e.stderr, "rigz: a file above was kept, so rigz did not write its own there. Move it, then run: rigz setup core ai-launchers")
		}
	}
	// The entry of the old tool in the list of justz, after the shims: justz
	// takes away only a file that it wrote, and those are the shims of rigz now.
	for i := range items {
		if items[i].Kind != migrate.KindList || items[i].Action != migrate.ActRun {
			continue
		}
		if !rigzShim(filepath.Join(p.ShimDir, oldListName)) {
			fmt.Fprintf(e.stderr, "rigz: %s is not the shim of rigz, so the entry of justz stays. Later: justz shim remove %s\n", termtext.Quote(filepath.Join(p.ShimDir, oldListName)), oldListName)
			continue
		}
		justz, err := e.lookPath("justz")
		if err != nil {
			continue
		}
		if _, code, err := e.runCapture([]string{justz, "shim", "remove", oldListName}, e.environ()); err == nil && code == 0 {
			items[i].Done = true
		} else {
			fmt.Fprintf(e.stderr, "rigz: justz did not remove its entry. Run: justz shim remove %s\n", oldListName)
		}
	}
	// With justz on the machine the old name becomes a shim of justz on the
	// files of rigz, as the command name of an overlay is: a bare command name
	// and the completion then work as they did.
	names := e
	if asJSON {
		names.stdout = e.stderr
	}
	syncNames(names)
	return migrateReport(e, items, asJSON, false, 0)
}

// oldListName is the name that the old tool registered with justz.
const oldListName = "tz"

// rigzShim reports whether the file is a shim that rigz wrote.
func rigzShim(path string) bool {
	data, err := os.ReadFile(path)
	return err == nil && bytes.Contains(data, []byte("\n# managed by rigz\n"))
}

// oldListEntry is the item for the entry of the old tool in the shim list of
// justz. The entry stays when rigz takes the place of the shim files, and
// "justz shim doctor" then reports a fault that nobody can act on. It is an
// item when the shim file is that of rigz already, or becomes it in this run.
func oldListEntry(e env, p migrate.Places, items []migrate.Item) []migrate.Item {
	justz, err := e.lookPath("justz")
	if err != nil {
		return nil
	}
	have, err := shims(e, justz)
	if err != nil {
		return nil
	}
	justfile, ok := have[oldListName]
	if !ok {
		return nil
	}
	file := filepath.Join(p.ShimDir, oldListName)
	becomes := false
	for _, item := range items {
		if item.Kind == migrate.KindShim && item.Action == migrate.ActReplace && item.From == file {
			becomes = true
		}
	}
	if !becomes && !rigzShim(file) {
		return nil
	}
	return []migrate.Item{{Kind: migrate.KindList, From: "the entry " + oldListName + " in the shim list of justz (" + justfile + ")",
		Action: migrate.ActRun, Note: "justz shim remove " + oldListName + "; the shims of rigz stay"}}
}

func unique(list []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, v := range list {
		if !seen[v] {
			seen[v] = true
			out = append(out, v)
		}
	}
	return out
}

// migrateReport prints the items and gives the exit code: 0, also when a step
// is left for the person, because rigz did its part.
func migrateReport(e env, items []migrate.Item, asJSON, dry bool, todo int) int {
	if asJSON {
		if items == nil {
			items = []migrate.Item{}
		}
		out, _ := json.MarshalIndent(struct {
			DryRun bool           `json:"dryRun"`
			Todo   int            `json:"todo"`
			Items  []migrate.Item `json:"items"`
		}{dry, todo, items}, "", "  ")
		fmt.Fprintln(e.stdout, string(out))
		return exit.OK
	}
	if len(items) == 0 {
		fmt.Fprintln(e.stdout, "Nothing of the old tool is on this machine.")
		return exit.OK
	}
	migratePrint(e, items, true)
	switch {
	case dry && todo > 0:
		fmt.Fprintf(e.stdout, "\n%d changes would be made. Run: rigz migrate\n", todo)
	case todo == 0:
		done := 0
		for _, item := range items {
			if item.Done {
				done++
			}
		}
		if done > 0 {
			fmt.Fprintf(e.stdout, "\n%d changes made. Open a new terminal, then run: rigz doctor\n", done)
		} else {
			fmt.Fprintln(e.stdout, "\nNothing to change.")
		}
	}
	return exit.OK
}

func migratePrint(e env, items []migrate.Item, result bool) {
	for _, item := range items {
		mark, text := "  •", ""
		switch item.Action {
		case migrate.ActCopy:
			text = fmt.Sprintf("copy %s to %s", item.From, item.To)
		case migrate.ActReplace:
			text = fmt.Sprintf("replace %s (%s)", item.From, item.Note)
		case migrate.ActRun:
			text = fmt.Sprintf("remove %s (%s)", item.From, item.Note)
		case migrate.ActSkip:
			mark, text = "  -", fmt.Sprintf("leave %s: %s", item.From, item.Note)
		case migrate.ActTell:
			mark = "  →"
			if item.To != "" {
				text = fmt.Sprintf("%s is now %s: %s", item.From, item.To, item.Note)
			} else {
				text = fmt.Sprintf("%s: %s", item.From, item.Note)
			}
		}
		if result && item.Done {
			mark = "  ✅"
		}
		// The text names files of the home folder.
		fmt.Fprintf(e.stdout, "%s %-8s %s\n", mark, item.Kind, termtext.Line(text))
	}
}
