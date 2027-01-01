// Package module reads what the run engine needs from the manifest of every
// module: its needs, the systems it runs on, and the hooks in its folder.
// docs/design.md, "Hook contract" and "Discovery", is the contract.
package module

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"

	"github.com/igorlino/rigz/internal/datalist"
	"github.com/igorlino/rigz/internal/platform"
	"github.com/igorlino/rigz/internal/registry"
	"github.com/igorlino/termtext"
)

// The hooks, in the order in which a module can meet them.
const (
	Check     = "check"
	Install   = "install"
	Configure = "configure"
	Update    = "update"
	Uninstall = "uninstall"
)

// Hooks lists every hook name.
var Hooks = []string{Check, Install, Configure, Update, Uninstall}

// HooksDir is the folder of the hooks, below the folder of a module.
const HooksDir = "hooks"

// SudoTag marks a command that asks the engine to run a command as root.
// The hooks of a module that has such a command can ask too.
const SudoTag = "needs-sudo"

// DefaultCheckSeconds is the time limit of a check hook. One check that hangs
// must not block rigz doctor; the other hooks have no limit unless the manifest sets one.
const DefaultCheckSeconds = 30

// Point is an extension point: a place where a module can replace or extend
// what the core does (docs/design.md, "Extension points").
type Point struct {
	ID string
	// Many is true when every module that claims the point takes part. A point
	// without it has one owner.
	Many bool
	Desc string
}

// Points lists the extension points. The ids are fixed: a manifest names the
// points it uses in "extends", and a script of the core finds the files of the
// owners through extension_files (lib/engine.sh).
var Points = []Point{
	{ID: "ai.launch-route", Desc: "The launch route of an agent"},
	{ID: "sbx.kit", Desc: "The sandbox kit"},
	{ID: "sec.fleet-host", Desc: "The repository host of the fleet scan"},
	{ID: "pkg.credentials", Many: true, Desc: "Registry and credential files"},
}

// PointOf returns the extension point with the id.
func PointOf(id string) (Point, bool) {
	for _, p := range Points {
		if p.ID == id {
			return p, true
		}
	}
	return Point{}, false
}

// ExtDir is the folder of the files of the extension points, below the folder
// of a module: ext/<point>.sh.
const ExtDir = "ext"

// Module is one module of the root.
type Module struct {
	ID string `json:"id"`
	// Dir is the folder of the module.
	Dir string `json:"-"`
	// Source says where the module comes from: "core", or the name of its overlay.
	Source   string   `json:"source"`
	OS       []string `json:"os,omitempty"`
	Requires []string `json:"requires,omitempty"`
	// Host is what the module needs of the machine beyond its system: a
	// Windows host, a desktop. Without one of them the module is disabled.
	Host []string `json:"host,omitempty"`
	Uses []string `json:"uses,omitempty"`
	// Extends lists the extension points that the module claims.
	Extends []string `json:"extends,omitempty"`
	// Provides lists the modules that this one stands in for.
	Provides []string `json:"provides,omitempty"`
	// DryRun lists the hooks that change nothing when RIGZ_DRY_RUN is set.
	DryRun []string `json:"dryRun,omitempty"`
	// Timeout is the time limit of a hook, in seconds.
	Timeout map[string]int `json:"timeout,omitempty"`
	// Sudo is true when a command of the module has the tag needs-sudo.
	Sudo bool `json:"sudo,omitempty"`
	// SudoHooks lists the hooks that can run a command as root. Nil means that
	// the manifest does not say, and then each hook of such a module can.
	SudoHooks []string `json:"sudoHooks,omitempty"`
	// Lists are the data lists of the module that an overlay can change.
	Lists []datalist.Spec `json:"lists,omitempty"`
	// Hooks lists the hooks that the folder holds, in the order of Hooks.
	Hooks   []string `json:"hooks"`
	Enabled bool     `json:"enabled"`
	// Reason says why the module is disabled.
	Reason string `json:"reason,omitempty"`
	// OtherSystem is true when the module is disabled because it is for another system.
	OtherSystem bool `json:"-"`
}

// manifest is the part of a module.json that this package reads.
type manifest struct {
	ID       string          `json:"id"`
	OS       []string        `json:"os"`
	Requires []string        `json:"requires"`
	Host     []string        `json:"host"`
	Uses     []string        `json:"uses"`
	Extends  []string        `json:"extends"`
	Provides []string        `json:"provides"`
	DryRun   []string        `json:"dryRun"`
	Sudo     []string        `json:"sudoHooks"`
	Timeout  map[string]int  `json:"timeout"`
	Lists    []datalist.Spec `json:"lists"`
	Groups   map[string]struct {
		Commands map[string]struct {
			Tags    []string `json:"tags"`
			Systems map[string]struct {
				Tags []string `json:"tags"`
			} `json:"systems"`
		} `json:"commands"`
	} `json:"groups"`
}

// Load reads every module of the roots and returns them in the order in which
// their hooks run: a module after the ones it requires, then the core module,
// then by id. A module is disabled when it is for another system, when the
// local file skips it, when it has a fault, or when a module it requires is
// missing or disabled. A loop in requires among the modules of rigz itself is
// an error that names the loop.
//
// faults names the folders that the registry left out, with the reason
// (registry.LoadAll). A module of an overlay with a fault is disabled and
// listed; it never stops rigz, and it never takes the place of another module:
// of two modules that want the same thing, the one that loads later loses.
func Load(roots []registry.Root, system string, skipped []string, faults map[string]string, host ...string) ([]Module, error) {
	byID := map[string]*Module{}
	var ids []string
	// load is the order of loading: the core, then the overlays as registered.
	var load, rejected []*Module
	for _, root := range roots {
		paths, err := root.Manifests()
		if err != nil {
			return nil, err
		}
		overlay := root.Source != registry.CoreSource
		for _, path := range paths {
			m, err := read(path)
			if err != nil && !overlay {
				return nil, err
			}
			if err != nil {
				// The manifest does not parse: the folder name stands for the id.
				m = &Module{ID: filepath.Base(filepath.Dir(path)), Dir: filepath.Dir(path), Hooks: []string{}, Reason: err.Error()}
			}
			m.Source = root.Source
			m.Enabled = m.Reason == ""
			if reason, ok := faults[m.Dir]; ok && m.Enabled {
				m.Enabled, m.Reason = false, reason
			}
			if _, taken := byID[m.ID]; taken || (!m.Enabled && overlay) {
				// A module with a fault does not take part in the order or in
				// the needs of another module; it is only listed.
				m.Enabled = false
				rejected = append(rejected, m)
				continue
			}
			switch {
			case len(m.OS) > 0 && !slices.Contains(m.OS, system):
				m.Enabled, m.OtherSystem, m.Reason = false, true, "runs on "+strings.Join(m.OS, " and ")+" only"
			case platform.Lacks(m.Host, host) != "":
				// As for another system: the module is not for this machine, and
				// nobody has to do anything about it.
				m.Enabled, m.OtherSystem, m.Reason = false, true, platform.HostReason(platform.Lacks(m.Host, host))
			case slices.Contains(skipped, m.ID):
				m.Enabled, m.Reason = false, "disabled in the local file (enable it: rigz module enable "+m.ID+")"
			}
			byID[m.ID] = m
			ids = append(ids, m.ID)
			load = append(load, m)
		}
	}
	// A point with one owner: the module that loads later is disabled, never both.
	owner := map[string]string{}
	// stand maps the id of a module to the enabled module that stands in for it.
	stand := map[string]string{}
	for _, m := range load {
		if !m.Enabled {
			continue
		}
		for _, id := range m.Extends {
			p, ok := PointOf(id)
			switch other := owner[id]; {
			case !ok:
				m.Enabled, m.Reason = false, fmt.Sprintf("extends %q, which is not an extension point", id)
			case !p.Many && other != "":
				m.Enabled, m.Reason = false, fmt.Sprintf("extends %s, which takes one owner and has %s", id, other)
			}
		}
		for _, id := range m.Provides {
			switch other, ok := byID[id]; {
			case m.Source == registry.CoreSource:
				m.Enabled, m.Reason = false, "provides is for a module of an overlay"
			case !ok:
				m.Enabled, m.Reason = false, fmt.Sprintf("provides %s, which is not a module", id)
			case other.Enabled:
				m.Enabled, m.Reason = false, fmt.Sprintf("provides %s, which is enabled (leave it out first: rigz module disable %s)", id, id)
			case stand[id] != "":
				m.Enabled, m.Reason = false, fmt.Sprintf("provides %s, and %s does already", id, stand[id])
			}
		}
		if !m.Enabled {
			continue
		}
		for _, id := range m.Extends {
			owner[id] = m.ID
		}
		for _, id := range m.Provides {
			stand[id] = m.ID
		}
	}
	var order []string
	for {
		var err error
		if order, err = sorted(byID, slices.Clone(ids)); err == nil {
			break
		}
		// A loop with a module of an overlay disables those modules; a loop
		// among the modules of rigz itself is a fault of rigz.
		var loop *loopError
		found := false
		if errors.As(err, &loop) {
			for _, id := range loop.ids {
				if m := byID[id]; m != nil && m.Source != registry.CoreSource {
					m.Enabled, m.Reason = false, err.Error()
					rejected = append(rejected, m)
					delete(byID, id)
					ids = slices.DeleteFunc(ids, func(have string) bool { return have == id })
					found = true
				}
			}
		}
		if !found {
			return nil, err
		}
	}
	out := make([]Module, 0, len(order)+len(rejected))
	for _, id := range order {
		m := byID[id]
		// The modules it requires are earlier in the order, so their state is final here.
		for _, need := range m.Requires {
			if !m.Enabled {
				break
			}
			dep, ok := byID[need]
			switch {
			case !ok:
				m.Enabled, m.Reason = false, fmt.Sprintf("requires %s, which is not a module", need)
			case !dep.Enabled && stand[need] != "" && byID[stand[need]].Enabled:
				// Another module stands in for it.
			case !dep.Enabled:
				m.Enabled, m.Reason = false, fmt.Sprintf("requires %s, which is disabled", need)
			}
		}
		out = append(out, *m)
	}
	for _, m := range rejected {
		out = append(out, *m)
	}
	// A reason can quote a manifest or name a file of an overlay, and it is
	// printed and put into the JSON as one row.
	for i := range out {
		out[i].Reason = termtext.Line(out[i].Reason)
	}
	return out, nil
}

// Owners returns the enabled modules that claim the extension point, in the
// order of the list.
func Owners(modules []Module, point string) []Module {
	var out []Module
	for _, m := range modules {
		if m.Enabled && slices.Contains(m.Extends, point) {
			out = append(out, m)
		}
	}
	return out
}

// read reads one manifest and finds the hooks of its folder.
func read(path string) (*Module, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var raw manifest
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	m := &Module{
		ID: raw.ID, Dir: filepath.Dir(path), Source: registry.CoreSource,
		OS: raw.OS, Host: raw.Host, Requires: raw.Requires, Uses: raw.Uses, DryRun: raw.DryRun, SudoHooks: raw.Sudo, Timeout: raw.Timeout, Lists: raw.Lists,
		Extends: raw.Extends, Provides: raw.Provides,
	}
	for _, id := range raw.Extends {
		if _, ok := PointOf(id); !ok {
			return nil, fmt.Errorf("%s: extends %q, which is not an extension point", path, id)
		}
		if _, err := os.Stat(m.ExtPath(id)); err != nil {
			return nil, fmt.Errorf("%s: extends %s, and the module has no %s", path, id, filepath.Join(ExtDir, id+".sh"))
		}
	}
	for hook := range raw.Timeout {
		if !slices.Contains(Hooks, hook) {
			return nil, fmt.Errorf("%s: timeout names %q, which is not a hook", path, hook)
		}
	}
	for _, hook := range raw.DryRun {
		if !slices.Contains(Hooks, hook) {
			return nil, fmt.Errorf("%s: dryRun names %q, which is not a hook", path, hook)
		}
	}
	for _, hook := range raw.Sudo {
		if !slices.Contains(Hooks, hook) {
			return nil, fmt.Errorf("%s: sudoHooks names %q, which is not a hook", path, hook)
		}
	}
	for _, g := range raw.Groups {
		for _, c := range g.Commands {
			if slices.Contains(c.Tags, SudoTag) {
				m.Sudo = true
			}
			for _, s := range c.Systems {
				if slices.Contains(s.Tags, SudoTag) {
					m.Sudo = true
				}
			}
		}
	}
	m.Hooks = []string{}
	for _, hook := range Hooks {
		if info, err := os.Stat(m.HookPath(hook)); err == nil && info.Mode().IsRegular() {
			m.Hooks = append(m.Hooks, hook)
		}
	}
	return m, nil
}

// loopError names the modules that require each other in a loop.
type loopError struct{ ids []string }

func (e *loopError) Error() string {
	return "the modules require each other in a loop: " + strings.Join(e.ids, " -> ")
}

// sorted returns the ids so that a module comes after the ones it requires
// and, where it can, after the ones it uses,
// and where that leaves a choice, the core module first and the others by id. A need that is not a module does not
// take part in the order; Load reports it.
func sorted(byID map[string]*Module, ids []string) ([]string, error) {
	// The core module holds rigz itself, so it comes first where nothing else decides.
	sort.Slice(ids, func(i, j int) bool {
		if (ids[i] == registry.CoreGroup) != (ids[j] == registry.CoreGroup) {
			return ids[i] == registry.CoreGroup
		}
		return ids[i] < ids[j]
	})
	const (
		fresh = iota
		open
		done
	)
	state := map[string]int{}
	var order, trail []string
	var visit func(id string) error
	visit = func(id string) error {
		switch state[id] {
		case done:
			return nil
		case open:
			return &loopError{ids: append(slices.Clone(trail[slices.Index(trail, id):]), id)}
		}
		state[id] = open
		trail = append(trail, id)
		needs := slices.Clone(byID[id].Requires)
		sort.Strings(needs)
		for _, need := range needs {
			if _, ok := byID[need]; !ok {
				continue
			}
			if err := visit(need); err != nil {
				return err
			}
		}
		// A module that one path uses comes earlier too, when the order is free:
		// the skills install with the npx that the module of Node.js brings. It is
		// a wish, not a need, so a loop through "uses" is no fault.
		uses := slices.Clone(byID[id].Uses)
		sort.Strings(uses)
		for _, use := range uses {
			if _, ok := byID[use]; !ok || state[use] != fresh {
				continue
			}
			if err := visit(use); err != nil {
				return err
			}
		}
		trail = trail[:len(trail)-1]
		state[id] = done
		order = append(order, id)
		return nil
	}
	for _, id := range ids {
		if err := visit(id); err != nil {
			return nil, err
		}
	}
	return order, nil
}

// ExtPath is where the file of the module for an extension point is.
func (m Module) ExtPath(point string) string {
	return filepath.Join(m.Dir, ExtDir, point+".sh")
}

// HookPath is where the file of a hook is, whether it exists or not.
func (m Module) HookPath(hook string) string {
	return filepath.Join(m.Dir, HooksDir, hook+".sh")
}

// Has reports whether the module has the hook.
func (m Module) Has(hook string) bool {
	return slices.Contains(m.Hooks, hook)
}

// Limit is the time limit of a hook in seconds; 0 is no limit.
func (m Module) Limit(hook string) int {
	if n, ok := m.Timeout[hook]; ok {
		return n
	}
	if hook == Check {
		return DefaultCheckSeconds
	}
	return 0
}

// Find returns the module with the id.
func Find(modules []Module, id string) (Module, bool) {
	for _, m := range modules {
		if m.ID == id {
			return m, true
		}
	}
	return Module{}, false
}

// Dependents returns the enabled modules that require the id, directly or
// through another module, in the order of the list.
func Dependents(modules []Module, id string) []string {
	hit := map[string]bool{id: true}
	var out []string
	// The list is in the order of requires, so one pass finds every level.
	for _, m := range modules {
		if !m.Enabled || hit[m.ID] {
			continue
		}
		for _, need := range m.Requires {
			if hit[need] {
				hit[m.ID] = true
				out = append(out, m.ID)
				break
			}
		}
	}
	return out
}

// NeedsSudo reports whether the hook can run a command as root, so that a run
// asks for the password before it starts.
func (m Module) NeedsSudo(hook string) bool {
	return m.Sudo && m.Has(hook) && (m.SudoHooks == nil || slices.Contains(m.SudoHooks, hook))
}
