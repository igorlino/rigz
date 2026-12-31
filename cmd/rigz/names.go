package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/igorlino/rigz/internal/datalist"
	"github.com/igorlino/rigz/internal/exit"
	"github.com/igorlino/rigz/internal/gen"
	"github.com/igorlino/rigz/internal/migrate"
	"github.com/igorlino/rigz/internal/overlay"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

// A command name of an overlay is a second name for rigz: a shim of justz on
// files that rigz writes for that overlay, with the name in the place of
// "rigz" (docs/overlays.md, "A command name of its own"). Every recipe of
// these files starts rigz, so the name runs the approved copy of the overlay
// with the same checks, flags and exit codes.

// namesFile records, in the state folder, the names whose shim rigz asked
// justz for: rigz removes only these.
const namesFile = "names.json"

const justzInstall = "brew trust --formula igorlino/tap/justz && brew install igorlino/tap/justz"

// wantedName is the command name that one overlay asks for. The old name of
// rigz (tz, on a machine that had the old tool) is such a name with no overlay.
type wantedName struct {
	name, overlay string
}

// owner says whose name it is, for a message.
func (w wantedName) owner() string {
	if w.overlay == "" {
		return "the old name of rigz"
	}
	return "the command name of the overlay " + w.overlay
}

// oldNameScripts are the scripts that "rigz migrate" writes for the old name
// where justz is absent: tz runs rigz, and tzh runs rigz help. With justz the
// old name is a shim of justz, as the name of an overlay is, and these go.
func oldNameScripts(e env, state string) []string {
	dir := migratePlaces(e, state).ShimDir
	var found []string
	for _, name := range []string{migrate.OldName, migrate.OldName + registry.HelpSuffix} {
		if file := filepath.Join(dir, name); rigzShim(file) {
			found = append(found, file)
		}
	}
	return found
}

// oldNameWanted reports whether this machine has the old name: rigz recorded
// its shim, or the scripts of a migration are there.
func oldNameWanted(e env, state string) bool {
	if owner, recorded := loadNames(state)[migrate.OldName]; recorded && owner == "" {
		return true
	}
	return rigzShim(filepath.Join(migratePlaces(e, state).ShimDir, migrate.OldName))
}

// wantedNames lists the names of the overlays in use, in the order of their
// registration, and what there is to say about a name that is not given. The
// name of an overlay is the approved one; that of an overlay of its author is
// read from its folder, which has no approval.
func wantedNames(e env, s *session) (names []wantedName, notes []string) {
	owner := map[string]string{}
	for _, o := range s.overlays {
		if o.Reason != "" {
			continue
		}
		name := o.Approved.Command
		if o.Dev {
			sum, err := overlay.Describe(o.Path)
			if err != nil {
				continue
			}
			name = sum.Command
		}
		if name == "" {
			continue
		}
		if err := registry.ValidCommandName(name); err != nil {
			notes = append(notes, fmt.Sprintf("the overlay %s: %v", o.Name, err))
			continue
		}
		if first, taken := owner[name]; taken {
			notes = append(notes, fmt.Sprintf("the overlay %s wants the command name %s, which the overlay %s has; the first keeps it", o.Name, name, first))
			continue
		}
		owner[name] = o.Name
		names = append(names, wantedName{name, o.Name})
	}
	// An overlay that asks for the old name has it; else it is the name of rigz.
	if _, taken := owner[migrate.OldName]; !taken && oldNameWanted(e, s.state) {
		names = append(names, wantedName{migrate.OldName, ""})
	}
	return names, notes
}

// wholeMachine is what a person who knows one overlay by its name must hear:
// three commands of that name are not about the overlay alone.
const wholeMachine = "Its setup, update and doctor work on the whole machine."

// nameTagline is the line below the heading of the help of a command name:
// what the name is, the modules whose lists the overlay changes, and that
// three commands are about the whole machine. It is one line of a heading, so
// it names the owner of a list and not each file. It reads the names of the
// data files only, because every run of rigz asks for it.
func nameTagline(s *session, overlayName string) string {
	if overlayName == "" {
		return "The old name of rigz. " + wholeMachine
	}
	seen := map[string]bool{}
	for _, m := range s.modules {
		if m.Source != overlayName || !m.Enabled {
			continue
		}
		var names []string
		entries, _ := os.ReadDir(filepath.Join(m.Dir, "data"))
		for _, entry := range entries {
			names = append(names, entry.Name())
			// The app catalog has a form of its own, and no entry in "lists".
			if entry.Name() == overlay.AppsPrefix+s.system+".json" {
				seen["apps"] = true
			}
		}
		for _, found := range datalist.Find(names, m.Uses) {
			seen[found.Owner] = true
		}
	}
	owners := make([]string, 0, len(seen))
	for owner := range seen {
		owners = append(owners, owner)
	}
	sort.Strings(owners)
	text := "rigz with the overlay " + overlayName
	switch n := len(owners); {
	case n == 1:
		text += ", which changes the lists of " + owners[0]
	case n > 1:
		text += ", which changes the lists of " + strings.Join(owners[:n-1], ", ") + " and " + owners[n-1]
	}
	return text + ". " + wholeMachine
}

func loadNames(state string) map[string]string {
	out := map[string]string{}
	if data, err := os.ReadFile(filepath.Join(state, namesFile)); err == nil {
		_ = json.Unmarshal(data, &out)
	}
	return out
}

func saveNames(state string, names map[string]string) error {
	data, err := json.MarshalIndent(names, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(state, 0o755); err != nil {
		return err
	}
	return writeIfChanged(filepath.Join(state, namesFile), append(data, '\n'))
}

// shims asks justz for the shims that it knows: name -> justfile.
func shims(e env, justz string) (map[string]string, error) {
	out, code, err := e.runCapture([]string{justz, "shim", "list", "--json"}, e.environ())
	if err != nil || code != 0 {
		return nil, fmt.Errorf("justz shim list failed")
	}
	var list struct {
		Shims []struct {
			Name     string `json:"name"`
			Justfile string `json:"justfile"`
		} `json:"shims"`
	}
	if err := json.Unmarshal(out, &list); err != nil {
		return nil, fmt.Errorf("justz shim list: %w", err)
	}
	found := map[string]string{}
	for _, shim := range list.Shims {
		found[shim.Name] = shim.Justfile
	}
	return found, nil
}

// samePath compares two paths of one file: a state folder is often behind a
// link, and justz records the path that it resolved.
func samePath(a, b string) bool {
	if ra, err := filepath.EvalSymlinks(a); err == nil {
		a = ra
	}
	if rb, err := filepath.EvalSymlinks(b); err == nil {
		b = rb
	}
	return a == b
}

// overlayNames brings the command names of the overlays up to date: the files
// and the shim of each name, and no shim for a name that no overlay has any
// more. With check it changes nothing and reports what is not in place.
//
// rigz never takes a name from another program: justz refuses to write over a
// file that it did not write, and rigz does not ask it to replace a shim of
// another project.
func overlayNames(e env, s *session, check bool) int {
	wanted, notes := wantedNames(e, s)
	for _, note := range notes {
		fmt.Fprintf(e.stderr, "rigz: %s\n", note)
	}
	mine := loadNames(s.state)
	if len(wanted) == 0 && len(mine) == 0 {
		if !check {
			fmt.Fprintln(e.stdout, "No overlay asks for a command name.")
		}
		return exit.OK
	}
	justz, err := e.lookPath("justz")
	if err != nil && len(mine) == 0 && len(wanted) == 1 && wanted[0].overlay == "" {
		// The scripts of the migration run rigz without justz.
		if check {
			fmt.Fprintf(e.stdout, "  ✅  %-12s the old name of rigz, as a plain script: justz is not installed\n", wanted[0].name)
		}
		return exit.OK
	}
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: a command name of an overlay needs justz, which is not on PATH. Install it: %s\n", justzInstall)
		return exit.Failed
	}
	have, err := shims(e, justz)
	if err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	skip := map[string]bool{}
	for _, m := range s.modules {
		if m.Source != registry.CoreSource && !m.Enabled {
			skip[m.Dir] = true
		}
	}
	// taken is a name that another program has: only a person can settle that.
	failed, taken := false, false
	keep := map[string]string{}
	for _, w := range wanted {
		justfile := filepath.Join(s.state, "names", w.name, "justfile")
		registered := have[w.name] != "" && samePath(have[w.name], justfile)
		if check {
			_, statErr := os.Stat(justfile)
			switch {
			case have[w.name] != "" && !registered:
				fmt.Fprintf(e.stdout, "  ⚠️  %-12s the name belongs to another project of justz (%s); it cannot be %s\n", w.name, termtext.Line(have[w.name]), w.owner())
				taken = true
			case !registered || statErr != nil:
				fmt.Fprintf(e.stdout, "  ❌  %-12s %s is not in place (run: rigz overlay names)\n", w.name, w.owner())
				failed = true
			default:
				fmt.Fprintf(e.stdout, "  ✅  %-12s %s\n", w.name, w.owner())
				keep[w.name] = w.overlay
			}
			continue
		}
		if have[w.name] != "" && !registered {
			fmt.Fprintf(e.stderr, "rigz: the command name %s belongs to another project of justz (%s); it does not become %s.\n", w.name, have[w.name], w.owner())
			failed = true
			continue
		}
		dir, err := gen.EnsureNamed(s.dir, s.state, s.system, s.roots[1:], skip, w.name, nameTagline(s, w.overlay))
		if err != nil {
			fmt.Fprintf(e.stderr, "rigz: cannot write the files of %s: %v\n", w.name, err)
			failed = true
			continue
		}
		if !registered {
			// No --replace and no --force: a name that another program has stays its own.
			// justz writes over no file of another program. The scripts of the
			// old name are files of rigz: they step aside, and come back when
			// justz gives no shim.
			var aside []string
			if w.overlay == "" {
				aside = oldNameScripts(e, s.state)
				for _, file := range aside {
					_ = os.Rename(file, file+".rigz-old")
				}
			}
			out, code, err := e.runCapture([]string{justz, "shim", "add", dir, "--name", w.name, "--suffix", registry.HelpSuffix}, e.environ())
			if err != nil || code != 0 {
				for _, file := range aside {
					_ = os.Rename(file+".rigz-old", file)
				}
				// justz says why on its error output, which is above this line.
				what := fmt.Sprintf("the overlay %s does not get the command name %s", w.overlay, w.name)
				if w.overlay == "" {
					what = fmt.Sprintf("%s stays a plain script, which runs rigz by the full path of a command only", w.name)
				}
				fmt.Fprintf(e.stderr, "rigz: %s: justz gave no shim, for the reason above. rigz does not take a name from another program: move or rename the file that justz names, then run: rigz overlay names\n", what)
				if text := strings.TrimSpace(string(out)); text != "" {
					fmt.Fprint(e.stderr, indent(text+"\n"))
				}
				failed = true
				continue
			}
			for _, file := range aside {
				_ = os.Remove(file + ".rigz-old")
			}
			fmt.Fprintf(e.stdout, "  ✅  %-12s is a command now: %s (help: %s help, or %s%s <command>)\n", w.name, w.owner(), w.name, w.name, registry.HelpSuffix)
		} else {
			fmt.Fprintf(e.stdout, "  ✅  %-12s %s is up to date\n", w.name, w.owner())
		}
		keep[w.name] = w.overlay
	}
	if check {
		switch {
		case failed:
			return exit.Failed
		case taken:
			return exit.NeedsPerson
		}
		return exit.OK
	}
	// A name that rigz registered and that no overlay asks for any more.
	var gone []string
	for name := range mine {
		if _, still := keep[name]; !still {
			gone = append(gone, name)
		}
	}
	sort.Strings(gone)
	for _, name := range gone {
		still := false
		for _, w := range wanted {
			still = still || w.name == name
		}
		if still {
			// It failed above, and is tried again by the next run.
			keep[name] = mine[name]
			continue
		}
		justfile := filepath.Join(s.state, "names", name, "justfile")
		if have[name] != "" && samePath(have[name], justfile) {
			if _, code, err := e.runCapture([]string{justz, "shim", "remove", name}, e.environ()); err != nil || code != 0 {
				fmt.Fprintf(e.stderr, "rigz: cannot remove the command name %s; remove it with: %s\n", name, termtext.Join("justz", "shim", "remove", name))
				keep[name] = mine[name]
				failed = true
				continue
			}
		}
		_ = os.RemoveAll(filepath.Join(s.state, "names", name))
		fmt.Fprintf(e.stdout, "  🗑️   %-12s is no command any more: no overlay asks for it\n", termtext.Line(name))
	}
	writeCompletion(e, s.state, justz, len(keep) > 0)
	if err := saveNames(s.state, keep); err != nil {
		fmt.Fprintf(e.stderr, "rigz: %v\n", err)
		return exit.Failed
	}
	if failed {
		return exit.Failed
	}
	return exit.OK
}

func fileExists(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular()
}

// completionFile is the completion of zsh for the command names, in the state
// folder. "rigz shell init zsh" sources it.
func completionFile(state string) string {
	return filepath.Join(state, "names", "completion.zsh")
}

// completionFileBash is the same for bash; "rigz shell init bash" sources it.
func completionFileBash(state string) string {
	return filepath.Join(state, "names", "completion.bash")
}

// writeCompletion keeps the completion file in step with the names: justz
// prints the script, which asks justz what can come next, so the script
// changes only when a name does. Without a name the file goes.
func writeCompletion(e env, state, justz string, any bool) {
	for shell, path := range map[string]string{"zsh": completionFile(state), "bash": completionFileBash(state)} {
		if !any {
			_ = os.Remove(path)
			continue
		}
		out, code, err := e.runCapture([]string{justz, "completions", shell}, e.environ())
		if err != nil || code != 0 || len(out) == 0 {
			continue
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err == nil {
			_ = writeIfChanged(path, out)
		}
	}
}

// namedCommands lists the command names that rigz registered, for the help as
// JSON: a reader of it learns that such a name and rigz are one program.
func namedCommands(state string) []map[string]string {
	names := loadNames(state)
	keys := make([]string, 0, len(names))
	for name := range names {
		keys = append(keys, name)
	}
	sort.Strings(keys)
	out := []map[string]string{}
	for _, name := range keys {
		out = append(out, map[string]string{"name": name, "overlay": names[name], "same": "rigz"})
	}
	return out
}

// syncNames is overlayNames after a change of the overlays, with the list as
// it is now. A failure is told and does not undo the change.
func syncNames(e env) {
	s, _ := open(e)
	if s == nil {
		return
	}
	if wanted, _ := wantedNames(e, s); len(wanted) == 0 && len(loadNames(s.state)) == 0 {
		return
	}
	if overlayNames(e, s, false) != exit.OK {
		fmt.Fprintln(e.stderr, "rigz: the command names are not all in place; try again with: rigz overlay names")
	}
}

// refreshNames keeps the files of every command name in step with the
// manifests. A run of rigz does it, because the files hold the list of the
// commands: after an upgrade of rigz or a change of a module, a name would
// else not know a new command until the next setup. A failure is not one of
// the run.
//
// The runs that do it are a command of a module (dispatch), the help, and
// "rigz module". A bare name and a bare group of a name show a page of justz
// and start no such run, so their recipes ask for it first (runRefreshNames).
// The help of one command under a name (<name>h <command>) is justz alone: it
// shows the files as the last of these runs left them.
func refreshNames(s *session) {
	names := loadNames(s.state)
	if len(names) == 0 {
		return
	}
	skip := map[string]bool{}
	for _, m := range s.modules {
		if m.Source != registry.CoreSource && !m.Enabled {
			skip[m.Dir] = true
		}
	}
	for name := range names {
		_, _ = gen.EnsureNamed(s.dir, s.state, s.system, s.roots[1:], skip, name, nameTagline(s, names[name]))
	}
}

// namesAfterUpdate writes the files of the command names with the rigz that
// is on PATH after an update: the update may have brought a newer rigz, which
// has commands that the running one does not know. A failure is not one of
// the update; the next run of rigz tries again.
func namesAfterUpdate(e env, s *session) {
	if len(loadNames(s.state)) == 0 {
		return
	}
	rigz, err := e.lookPath("rigz")
	if err != nil {
		return
	}
	_, _, _ = e.runCapture([]string{rigz, "overlay", "names"}, e.environ())
}

// runRefreshNames is "rigz __names": refreshNames and nothing else. The recipe
// behind a bare command name runs it before justz reads the files. It prints
// nothing and always succeeds: a page of old files is better than no page.
func runRefreshNames(e env) int {
	quiet := e
	quiet.stdout, quiet.stderr = io.Discard, io.Discard
	if s, _ := open(quiet); s != nil {
		refreshNames(s)
	}
	return exit.OK
}
