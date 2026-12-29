// Package migrate finds what the old tool left on a machine and moves it to
// the places of rigz (docs/design.md, "Migration from the old tool").
//
// It deletes nothing. A file of configuration or state is copied, and the old
// one stays. A file that is replaced (the startup file, a shim) is first
// copied into a folder of kept files.
package migrate

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"
)

// OldName is the folder name of the old tool below the XDG folders.
const OldName = "tz"

// Places are the folders and files that a migration reads and writes.
type Places struct {
	OldConfig, NewConfig string   // ~/.config/tz, ~/.config/rigz
	OldState, NewState   string   // ~/.local/state/tz, ~/.local/state/rigz
	OldCache             string   // ~/.cache/tz
	OwnShims             []string // names in the shim folder that rigz asked justz for: no files of the old tool
	ShimDir              string   // ~/.local/bin
	Startup              string   // ~/.zshrc
	Skills               []string
	Kept                 string // where a replaced file is kept
}

// The kinds of an item.
const (
	KindConfig  = "config"
	KindState   = "state"
	KindCache   = "cache"
	KindStartup = "startup"
	KindShim    = "shim"
	KindSkill   = "skill"
	KindSetting = "setting"
	KindList    = "list" // the entry of the old tool in the shim list of justz
)

// The actions of an item.
const (
	ActCopy    = "copy"    // copy From to To; From stays
	ActReplace = "replace" // keep a copy of From, then rigz writes its own
	ActSkip    = "skip"    // nothing is done; Note says why
	ActTell    = "tell"    // the person does it; Note is the step
	ActRun     = "run"     // the caller runs a command; Note says which. Apply leaves it
)

// Item is one thing that the old tool left.
type Item struct {
	Kind   string `json:"kind"`
	From   string `json:"from,omitempty"`
	To     string `json:"to,omitempty"`
	Action string `json:"action"`
	Note   string `json:"note,omitempty"`
	Done   bool   `json:"done"`
}

// stateNames maps an entry of the old state folder to its place below the new one.
var stateNames = map[string]string{
	"phone":                 filepath.Join("modules", "tool-phone"),
	"skill-eval":            filepath.Join("modules", "skill-eval"),
	"wsl-latest":            filepath.Join("modules", "tool-wsl", "wsl-latest"),
	"winget-unelevated.txt": "winget-unelevated.txt",
}

// The start of the block of the old tool in the startup file, and the lines
// that belong to it. The patterns are those of the uninstall of the old tool.
const oldBlockStart = "# toolz global runner & completion (managed by toolz)"

var oldBlockLines = []*regexp.Regexp{
	regexp.MustCompile(`^# tz - Global toolz runner$`),
	regexp.MustCompile(`^unalias tz (pj )?(gk )?s-`),
	regexp.MustCompile(`^\s*alias\s+(tz|pj|gk|s-(claude|copilot|gemini|codex|agy|antigravity)|sbx-(claude|copilot|gemini|codex|agy|antigravity))=`),
	regexp.MustCompile(`^(tz|pj|gk|s-(claude|copilot|gemini|codex|agy|antigravity)|sbx-(claude|copilot|gemini|codex|agy|antigravity))\(\)\s*\{`),
	regexp.MustCompile(`^(\[\[|\[)\s+-f\s+.*(tz|pj)-completion\.zsh`),
	regexp.MustCompile(`justfile-authoring/scripts/completion\.zsh`),
	regexp.MustCompile(`justz completions zsh`),
	regexp.MustCompile(`^unalias gk 2>/dev/null \|\| true$`),
}

// StripStartup returns the startup file without the lines of the old tool, and
// how many lines it took out.
func StripStartup(text string) (string, int) {
	var out []string
	removed := 0
	for _, line := range strings.Split(text, "\n") {
		old := line == oldBlockStart
		for _, re := range oldBlockLines {
			if old {
				break
			}
			old = re.MatchString(line)
		}
		if old {
			removed++
			continue
		}
		out = append(out, line)
	}
	return strings.Join(out, "\n"), removed
}

// shimNames are the programs that the old tool wrote to the shim folder.
func shimNames() []string {
	names := []string{"tz", "tzh", "pj", "gk"}
	for _, agent := range []string{"claude", "agy", "antigravity", "codex", "copilot", "gemini"} {
		names = append(names, "s-"+agent, "sbx-"+agent)
	}
	return names
}

var (
	oldAgentShim = regexp.MustCompile(`(?m)^exec bash ".*/scripts/ai/[a-z]+\.sh" -r -s (seatbelt|sbx|bwrap) "\$@"$`)
	oldRunShim   = regexp.MustCompile(`(?m)^exec justz --as tzh? "\$@"$|^exec justz --as tz help "\$@"$|^exec just --justfile ".*" "\$@"$`)
)

// oldShim reports whether the file is a shim of the old tool: a script that
// starts a script of the old repository or the old runner, the old launcher of
// a git client, or a link to another shim of the old tool in the same folder.
func oldShim(dir, name string) bool {
	path := filepath.Join(dir, name)
	info, err := os.Lstat(path)
	if err != nil {
		return false
	}
	if info.Mode()&fs.ModeSymlink != 0 {
		target, err := os.Readlink(path)
		if err != nil {
			return false
		}
		if !filepath.IsAbs(target) {
			target = filepath.Join(dir, target)
		}
		if filepath.Dir(target) != dir || filepath.Base(target) == name {
			return false
		}
		for _, other := range shimNames() {
			if filepath.Base(target) == other {
				return oldShim(dir, other)
			}
		}
		return false
	}
	if !info.Mode().IsRegular() || info.Size() > 64<<10 {
		return false
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	if name == "gk" {
		return bytes.Contains(data, []byte("GK_DRY_RUN")) && bytes.Contains(data, []byte("GitKraken (WSL Linux) not found"))
	}
	return oldAgentShim.Match(data) || oldRunShim.Match(data)
}

// Find lists what the old tool left. settings are the names of old variables
// that are set (engine.OldEnv); newName gives the new name of one.
func Find(p Places, settings []string, newName func(string) string) ([]Item, error) {
	var items []Item

	// Configuration: every entry of the old folder goes to the new one.
	entries, err := os.ReadDir(p.OldConfig)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	for _, entry := range entries {
		items = append(items, copyItem(KindConfig, filepath.Join(p.OldConfig, entry.Name()), filepath.Join(p.NewConfig, entry.Name())))
	}

	// State: the entries that a module of rigz reads.
	entries, err = os.ReadDir(p.OldState)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	for _, entry := range entries {
		from := filepath.Join(p.OldState, entry.Name())
		to, known := stateNames[entry.Name()]
		if !known {
			items = append(items, Item{Kind: KindState, From: from, Action: ActSkip, Note: "no module of rigz reads it; it stays where it is"})
			continue
		}
		items = append(items, copyItem(KindState, from, filepath.Join(p.NewState, to)))
	}

	if _, err := os.Stat(p.OldCache); err == nil {
		items = append(items, Item{Kind: KindCache, From: p.OldCache, Action: ActSkip, Note: "a cache is built again; delete the folder when you no longer use the old tool"})
	}

	// The startup file.
	if data, err := os.ReadFile(p.Startup); err == nil {
		if _, removed := StripStartup(string(data)); removed > 0 {
			items = append(items, Item{Kind: KindStartup, From: p.Startup, Action: ActReplace,
				Note: fmt.Sprintf("%d lines of the old tool go, and the block of rigz comes", removed)})
		}
	} else if !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}

	// The shims.
	for _, name := range shimNames() {
		if slices.Contains(p.OwnShims, name) || !oldShim(p.ShimDir, name) {
			continue
		}
		note := "the shim of rigz takes its place"
		switch name {
		case "tz":
			note = "it becomes the old name of rigz: a shim that runs rigz"
		case "tzh":
			note = "it becomes a shim that runs rigz help"
		case "pj", "gk", "s-gemini", "sbx-gemini":
			note = "rigz has no such shim; it goes to the kept files"
		}
		items = append(items, Item{Kind: KindShim, From: filepath.Join(p.ShimDir, name), Action: ActReplace, Note: note})
	}

	// The skill of the old tool.
	for _, dir := range p.Skills {
		if _, err := os.Stat(filepath.Join(dir, "tz-cli", "SKILL.md")); err == nil {
			items = append(items, Item{Kind: KindSkill, From: filepath.Join(dir, "tz-cli"), Action: ActTell,
				Note: "run: rigz ai skills -i   (it installs rigz-cli and removes tz-cli)"})
			break
		}
	}

	// Settings under an old name.
	sort.Strings(settings)
	for _, name := range settings {
		items = append(items, Item{Kind: KindSetting, From: name, To: newName(name), Action: ActTell,
			Note: "it is still read; set the new name where you set the old one"})
	}
	return items, nil
}

func copyItem(kind, from, to string) Item {
	if _, err := os.Lstat(to); err == nil {
		return Item{Kind: kind, From: from, To: to, Action: ActSkip, Note: "the new place has it already; nothing is written over"}
	}
	return Item{Kind: kind, From: from, To: to, Action: ActCopy}
}

// Todo counts the items that Apply would change.
func Todo(items []Item) int {
	n := 0
	for _, item := range items {
		if item.Action == ActCopy || item.Action == ActReplace || item.Action == ActRun {
			n++
		}
	}
	return n
}

// Apply does the copies, and takes the old lines and the old shims away after
// it kept a copy of each file. It does not write the block or the shims of
// rigz: the caller runs the code of rigz for that, so that there is one place
// that knows their text. It stops at the first fault.
func Apply(p Places, items []Item) error {
	for i := range items {
		item := &items[i]
		switch {
		case item.Action == ActCopy:
			if err := copyTree(item.From, item.To); err != nil {
				return fmt.Errorf("%s: %w", item.From, err)
			}
		case item.Action == ActReplace && item.Kind == KindStartup:
			data, err := os.ReadFile(item.From)
			if err != nil {
				return err
			}
			if err := keep(p.Kept, item.From); err != nil {
				return err
			}
			text, _ := StripStartup(string(data))
			// Written into the file, not renamed over it: the file may be a
			// link of a dotfile manager. The mode stays.
			if err := os.WriteFile(item.From, []byte(text), 0o600); err != nil {
				return err
			}
		case item.Action == ActReplace && item.Kind == KindShim:
			if err := keep(p.Kept, item.From); err != nil {
				return err
			}
			if err := os.Remove(item.From); err != nil {
				return err
			}
		default:
			continue
		}
		item.Done = true
	}
	return nil
}

// keep copies a file into the folder of kept files, under its base name. A
// link is kept as a link.
func keep(dir, path string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	return copyTree(path, filepath.Join(dir, filepath.Base(path)))
}

// copyTree copies a file, a link or a folder with what is in it. The modes
// stay, and a link stays a link. It never writes over a file.
func copyTree(from, to string) error {
	info, err := os.Lstat(from)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(to), 0o700); err != nil {
		return err
	}
	switch {
	case info.Mode()&fs.ModeSymlink != 0:
		target, err := os.Readlink(from)
		if err != nil {
			return err
		}
		return os.Symlink(target, to)
	case info.IsDir():
		if err := os.Mkdir(to, info.Mode().Perm()|0o700); err != nil {
			return err
		}
		entries, err := os.ReadDir(from)
		if err != nil {
			return err
		}
		for _, entry := range entries {
			if err := copyTree(filepath.Join(from, entry.Name()), filepath.Join(to, entry.Name())); err != nil {
				return err
			}
		}
		return os.Chmod(to, info.Mode().Perm())
	case info.Mode().IsRegular():
		in, err := os.Open(from)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.OpenFile(to, os.O_WRONLY|os.O_CREATE|os.O_EXCL, info.Mode().Perm())
		if err != nil {
			return err
		}
		if _, err := io.Copy(out, in); err != nil {
			out.Close()
			return err
		}
		if err := out.Close(); err != nil {
			return err
		}
		return os.Chmod(to, info.Mode().Perm())
	default:
		return fmt.Errorf("not a file, a link or a folder")
	}
}
