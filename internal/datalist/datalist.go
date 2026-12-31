// Package datalist lets an overlay change a data list of a module.
//
// The owner of a list names it in its manifest ("lists"). A module of an
// overlay that names the owner in "uses" and has a file of the same name in
// its data folder changes the list: for a JSON list the file is
//
//	{"entries": [...], "skip": ["<key>", ...]}
//
// where an entry with the key of an entry of the list takes its place, any
// other entry is added, and "skip" leaves entries out. For a list whose
// entries are the members of an object, "entries" is an object. A text list
// (a Brewfile) gets the lines of the file at its end.
//
// Of two overlays that bring the same key, the first keeps it and the second
// is told: an overlay never changes what another overlay brought.
package datalist

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"slices"
	"sort"
	"strings"
)

// LeftOut is in the note for a file of an overlay that is not applied.
const LeftOut = " is left out: "

// SystemMark stands for the system in the file name of a spec.
const SystemMark = "<system>"

// Spec is one list of a module.
type Spec struct {
	// File is the name in the data folder; "<system>" stands for the system.
	File string `json:"file"`
	// At is the member of the document that holds the entries; empty when the
	// document itself is the list.
	At string `json:"at,omitempty"`
	// Key is the field of an entry that names it; empty when the entries are
	// the members of an object, which their names then name.
	Key string `json:"key,omitempty"`
	// KeyOr is the field that names an entry without the field Key: an entry
	// of the external skills without a name stands for a whole repository,
	// and its repository names it. Such a key is a path of two or more names
	// with "/" between them, so it is never the key of an entry with Key.
	KeyOr string `json:"keyOr,omitempty"`
	// Text is true for a list of lines, such as a Brewfile.
	Text bool `json:"text,omitempty"`
	// Required are the fields that every entry of an overlay must have, as a
	// text that is not empty: the fields that the scripts of the owner read.
	Required []string `json:"required,omitempty"`
	// Renamed has the keys that rigz renamed: the old key, then the new one.
	// A file of an overlay that names the old key is told, and the old key
	// has not left the list.
	Renamed map[string]string `json:"renamed,omitempty"`
}

// filePattern is what the file name of a list may be: one name, no folder.
var filePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*(<system>[A-Za-z0-9._-]*)?$`)

// ValidFile says what is wrong with the file name of a list. The name becomes
// a path in the data folder of a module and in the state folder.
func (s Spec) ValidFile() error {
	if !filePattern.MatchString(s.File) || strings.Contains(s.File, "..") {
		return fmt.Errorf("the file name %q of a list must be one plain name, without a folder", s.File)
	}
	return nil
}

// Name is the file name of the list on a system.
func (s Spec) Name(system string) string {
	return strings.ReplaceAll(s.File, SystemMark, system)
}

// Extra is the file of one overlay module for a list.
type Extra struct {
	// Overlay and Module say where the file comes from, and File is its path.
	Overlay, Module, File string
	Data                  []byte
}

func (x Extra) origin() string { return x.Overlay + "/" + x.Module }

// keyPattern is what the key of an entry may be: it becomes an argument of a
// program and a part of a path in the scripts that read the list. So it has
// no "/", and validKey also refuses "..".
var keyPattern = regexp.MustCompile(`^[A-Za-z0-9@][A-Za-z0-9@._+-]*$`)

func validKey(key string) bool {
	return keyPattern.MatchString(key) && !strings.Contains(key, "..")
}

// pathKeyPattern is what a key from the field KeyOr may be: names as those
// of keyPattern, with "/" between them. It has one "/" at least, so a key of
// this kind and a key of the field Key are never the same text.
var pathKeyPattern = regexp.MustCompile(`^[A-Za-z0-9@][A-Za-z0-9@._+-]*(/[A-Za-z0-9@][A-Za-z0-9@._+-]*)+$`)

func validPathKey(key string) bool {
	return pathKeyPattern.MatchString(key) && !strings.Contains(key, "..")
}

// entryKey is the key of an entry of a list: its field Key, or without it
// its field KeyOr. path is true for a key from KeyOr.
func entryKey(spec Spec, obj map[string]any) (key string, path bool) {
	if key, ok := obj[spec.Key].(string); ok && key != "" {
		return key, false
	}
	if spec.KeyOr != "" {
		if key, ok := obj[spec.KeyOr].(string); ok && key != "" {
			return key, true
		}
	}
	return "", false
}

// checkEntry says what is wrong with an entry of an overlay, beyond its key.
// The scripts of the owner give its fields to jq and to programs, and they
// were written for the entries of rigz: a missing field stops the command for
// every entry, and a text that starts with "-" reads as an option.
func checkEntry(spec Spec, key string, raw json.RawMessage) error {
	var v any
	if err := json.Unmarshal(raw, &v); err != nil {
		return fmt.Errorf("the entry %q is not JSON", key)
	}
	obj, ok := v.(map[string]any)
	if !ok {
		return fmt.Errorf("the entry %q is not an object", key)
	}
	for _, field := range spec.Required {
		if text, ok := obj[field].(string); !ok || strings.TrimSpace(text) == "" {
			return fmt.Errorf("the entry %q has no %q", key, field)
		}
	}
	if spec.Key != "" {
		// The fields of an entry of such a list are values, never arguments.
		for field, value := range obj {
			if text, ok := value.(string); ok && strings.HasPrefix(text, "-") {
				return fmt.Errorf("the field %q of the entry %q starts with \"-\"", field, key)
			}
		}
	}
	if field := controlIn(v); field != "" {
		return fmt.Errorf("the entry %q has a control character in %s", key, field)
	}
	return nil
}

// controlIn names the first text in v, or name of a member, that holds a
// control character: a tab or a line end moves the columns that a script reads.
func controlIn(v any) string {
	bad := func(s string) bool {
		return strings.ContainsFunc(s, func(r rune) bool { return r < 0x20 || r == 0x7f })
	}
	switch t := v.(type) {
	case string:
		if bad(t) {
			return "a text"
		}
	case []any:
		for _, item := range t {
			if where := controlIn(item); where != "" {
				return where
			}
		}
	case map[string]any:
		names := make([]string, 0, len(t))
		for name := range t {
			names = append(names, name)
		}
		sort.Strings(names)
		for _, name := range names {
			if bad(name) {
				return "the name of a field"
			}
			if where := controlIn(t[name]); where != "" {
				return fmt.Sprintf("%q", name)
			}
		}
	}
	return ""
}

// twice names a member that the JSON object raw has two times; a decoder
// keeps the last one and says nothing.
func twice(raw json.RawMessage) string {
	dec := json.NewDecoder(bytes.NewReader(raw))
	if tok, err := dec.Token(); err != nil || tok != json.Delim('{') {
		return ""
	}
	seen := map[string]bool{}
	for dec.More() {
		tok, err := dec.Token()
		name, ok := tok.(string)
		if err != nil || !ok {
			return ""
		}
		if seen[name] {
			return name
		}
		seen[name] = true
		var skip json.RawMessage
		if dec.Decode(&skip) != nil {
			return ""
		}
	}
	return ""
}

// linePattern is a line that an overlay may add to a Brewfile. A Brewfile is
// Ruby code, so a line of an overlay is one plain entry and nothing else.
var linePattern = regexp.MustCompile(`^(tap|brew|cask|mas|vscode|go|cargo|uv) "[A-Za-z0-9@][A-Za-z0-9@._/+ -]*"(, (id: [0-9]+|args: \[("[a-z-]+"(, )?)+\]))?$`)

type extraDoc struct {
	Entries json.RawMessage `json:"entries"`
	Skip    []string        `json:"skip"`
}

func parseExtra(spec Spec, x Extra) (keys []string, entries map[string]json.RawMessage, skip []string, err error) {
	var doc extraDoc
	dec := json.NewDecoder(bytes.NewReader(x.Data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&doc); err != nil {
		return nil, nil, nil, fmt.Errorf(`it is not {"entries": ..., "skip": [...]}: %w`, err)
	}
	if _, err := dec.Token(); err != io.EOF {
		return nil, nil, nil, fmt.Errorf("it has text after the JSON document")
	}
	if name := twice(x.Data); name != "" {
		return nil, nil, nil, fmt.Errorf("it has %q twice", name)
	}
	entries = map[string]json.RawMessage{}
	add := func(key string, path bool, raw json.RawMessage) error {
		if path && !validPathKey(key) {
			return fmt.Errorf("the %q %q of an entry without %q must be names with \"/\" between them", spec.KeyOr, key, spec.Key)
		}
		if !path && !validKey(key) {
			return fmt.Errorf("the key %q has a sign that a key must not have", key)
		}
		if err := checkEntry(spec, key, raw); err != nil {
			return err
		}
		if _, twice := entries[key]; twice {
			return fmt.Errorf("the key %q is there twice", key)
		}
		entries[key] = raw
		keys = append(keys, key)
		return nil
	}
	switch {
	case len(doc.Entries) == 0 || string(doc.Entries) == "null":
	case spec.Key == "":
		var obj map[string]json.RawMessage
		if err := json.Unmarshal(doc.Entries, &obj); err != nil {
			return nil, nil, nil, fmt.Errorf(`"entries" must be an object for this list: %w`, err)
		}
		if name := twice(doc.Entries); name != "" {
			return nil, nil, nil, fmt.Errorf("the key %q is there twice", name)
		}
		names := make([]string, 0, len(obj))
		for name := range obj {
			names = append(names, name)
		}
		sort.Strings(names)
		for _, name := range names {
			if err := add(name, false, obj[name]); err != nil {
				return nil, nil, nil, err
			}
		}
	default:
		var list []json.RawMessage
		if err := json.Unmarshal(doc.Entries, &list); err != nil {
			return nil, nil, nil, fmt.Errorf(`"entries" must be a list: %w`, err)
		}
		for i, raw := range list {
			key, path, err := keyOf(raw, spec)
			if err != nil {
				return nil, nil, nil, fmt.Errorf("entry %d: %w", i+1, err)
			}
			if err := add(key, path, raw); err != nil {
				return nil, nil, nil, err
			}
		}
	}
	for _, key := range doc.Skip {
		if !validKey(key) && (spec.KeyOr == "" || !validPathKey(key)) {
			return nil, nil, nil, fmt.Errorf("the key %q in \"skip\" has a sign that a key must not have", key)
		}
		if _, both := entries[key]; both {
			return nil, nil, nil, fmt.Errorf("the key %q is in \"entries\" and in \"skip\"", key)
		}
	}
	return keys, entries, doc.Skip, nil
}

func keyOf(raw json.RawMessage, spec Spec) (key string, path bool, err error) {
	var obj map[string]any
	if err := json.Unmarshal(raw, &obj); err != nil {
		return "", false, fmt.Errorf("it is not an object")
	}
	// A key that is there and is not a text is a fault, also when the other
	// field could name the entry.
	if v, has := obj[spec.Key]; has {
		if text, ok := v.(string); !ok || text == "" {
			return "", false, fmt.Errorf("it has no %q", spec.Key)
		}
	}
	if key, path = entryKey(spec, obj); key == "" {
		if spec.KeyOr != "" {
			return "", false, fmt.Errorf("it has no %q and no %q", spec.Key, spec.KeyOr)
		}
		return "", false, fmt.Errorf("it has no %q", spec.Key)
	}
	return key, path, nil
}

// Check lists what is wrong with the file of an overlay module, without the
// list that it changes.
func Check(spec Spec, x Extra) []string {
	if spec.Text {
		_, problems := textLines(x)
		return problems
	}
	if _, _, _, err := parseExtra(spec, x); err != nil {
		return []string{fmt.Sprintf("%s: %v", x.File, err)}
	}
	return nil
}

func textLines(x Extra) (lines, problems []string) {
	for i, line := range strings.Split(string(x.Data), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if !linePattern.MatchString(line) {
			problems = append(problems, fmt.Sprintf(`%s: line %d is not one plain entry, such as: brew "name"`, x.File, i+1))
			continue
		}
		lines = append(lines, line)
	}
	return lines, problems
}

// Merge gives the list with the files of the overlays applied, in their
// order. A file with a fault is left out as a whole, and notes says why; a
// note also names a key that an earlier overlay brought already, and an entry
// of rigz that changed since an overlay put its own in its place (seen, which
// can be nil).
func Merge(spec Spec, base []byte, extras []Extra, seen Seen) (merged []byte, notes []string, err error) {
	if spec.Text {
		return mergeText(base, extras)
	}
	var root any
	dec := json.NewDecoder(bytes.NewReader(base))
	dec.UseNumber()
	if err := dec.Decode(&root); err != nil {
		return nil, nil, fmt.Errorf("the list is not JSON: %w", err)
	}
	holder, _ := root.(map[string]any)
	var node any = root
	if spec.At != "" {
		if holder == nil {
			return nil, nil, fmt.Errorf("the list has no %q", spec.At)
		}
		node = holder[spec.At]
	}
	owner := map[string]string{} // key -> the overlay module that brought it
	for _, x := range extras {
		keys, entries, skip, err := parseExtra(spec, x)
		if err != nil {
			notes = append(notes, fmt.Sprintf("%s"+LeftOut+"%v", x.File, err))
			continue
		}
		for _, key := range keys {
			if now, ok := spec.Renamed[key]; ok {
				notes = append(notes, renamedNote(x, key, now))
			}
		}
		next, more, err := apply(spec, node, x, keys, entries, skip, owner, seen)
		if err != nil {
			notes = append(notes, fmt.Sprintf("%s"+LeftOut+"%v", x.File, err))
			continue
		}
		node = next
		notes = append(notes, more...)
	}
	if spec.At != "" {
		holder[spec.At] = node
	} else {
		root = node
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(root); err != nil {
		return nil, nil, err
	}
	return buf.Bytes(), notes, nil
}

func apply(spec Spec, node any, x Extra, keys []string, entries map[string]json.RawMessage, skip []string, owner map[string]string, seen Seen) (any, []string, error) {
	var notes []string
	// stale notes an entry of rigz that differs from the one this overlay
	// entry was first read against.
	stale := func(key string, have, mine any) {
		if _, fromOverlay := owner[key]; fromOverlay {
			return
		}
		b, _ := json.Marshal(have)
		m, _ := json.Marshal(mine)
		if seen.Stale(x.origin(), key, b, m) {
			notes = append(notes, StaleNote(x.File, key))
		}
	}
	decode := func(raw json.RawMessage) (any, error) {
		var v any
		dec := json.NewDecoder(bytes.NewReader(raw))
		dec.UseNumber()
		err := dec.Decode(&v)
		return v, err
	}
	taken := func(key string) bool {
		if first, ok := owner[key]; ok && first != x.origin() {
			notes = append(notes, fmt.Sprintf("%s: %q comes from %s already, and stays as it is", x.File, key, first))
			return true
		}
		return false
	}
	if spec.Key == "" {
		obj, ok := node.(map[string]any)
		if !ok {
			return nil, nil, fmt.Errorf("the list is not an object")
		}
		out := make(map[string]any, len(obj))
		for k, v := range obj {
			out[k] = v
		}
		for _, key := range skip {
			if _, ok := out[key]; !ok {
				notes = append(notes, gone(spec, x, key))
				continue
			}
			if !taken(key) {
				delete(out, key)
			}
		}
		for _, key := range keys {
			if taken(key) {
				continue
			}
			v, err := decode(entries[key])
			if err != nil {
				return nil, nil, err
			}
			if have, ok := out[key]; ok {
				stale(key, have, v)
			}
			out[key] = v
			owner[key] = x.origin()
		}
		return out, notes, nil
	}
	list, ok := node.([]any)
	if !ok {
		return nil, nil, fmt.Errorf("the list is not a list")
	}
	index := func(items []any, key string) int {
		for i, item := range items {
			if obj, ok := item.(map[string]any); ok {
				if have, _ := entryKey(spec, obj); have == key {
					return i
				}
			}
		}
		return -1
	}
	out := append([]any(nil), list...)
	for _, key := range skip {
		i := index(out, key)
		if i < 0 {
			notes = append(notes, gone(spec, x, key))
			continue
		}
		if !taken(key) {
			out = append(out[:i], out[i+1:]...)
		}
	}
	for _, key := range keys {
		if taken(key) {
			continue
		}
		v, err := decode(entries[key])
		if err != nil {
			return nil, nil, err
		}
		if i := index(out, key); i >= 0 {
			stale(key, out[i], v)
			out[i] = v
		} else {
			out = append(out, v)
		}
		owner[key] = x.origin()
	}
	return out, notes, nil
}

// gone is the note for a key in "skip" that the list does not have. It is not
// a fault: a later version of the list can drop an entry that an overlay left
// out, and the rest of the file of the overlay must still count.
func gone(spec Spec, x Extra, key string) string {
	if now, ok := spec.Renamed[key]; ok {
		return fmt.Sprintf("%s: \"skip\" names %q, which is %q in rigz now; name the new key", x.File, key, now)
	}
	return fmt.Sprintf("%s: \"skip\" names %q, which the list does not have; take it out of the file", x.File, key)
}

// renamedNote is the line for an entry of an overlay under a key that rigz
// renamed: it no longer takes the place of the entry of rigz, and stands
// beside it.
func renamedNote(x Extra, key, now string) string {
	return fmt.Sprintf("%s: the entry %q is %q in rigz now, so yours is added beside it; name the new key", x.File, key, now)
}

func mergeText(base []byte, extras []Extra) ([]byte, []string, error) {
	var notes []string
	have := map[string]bool{}
	for _, line := range strings.Split(string(base), "\n") {
		have[strings.TrimSpace(line)] = true
	}
	out := strings.TrimRight(string(base), "\n") + "\n"
	for _, x := range extras {
		lines, problems := textLines(x)
		if len(problems) > 0 {
			notes = append(notes, fmt.Sprintf("%s is left out: %s", x.File, strings.Join(problems, "; ")))
			continue
		}
		var fresh []string
		for _, line := range lines {
			if !have[line] {
				have[line] = true
				fresh = append(fresh, line)
			}
		}
		if len(fresh) > 0 {
			out += "\n# From the overlay " + x.origin() + "\n" + strings.Join(fresh, "\n") + "\n"
		}
	}
	return []byte(out), notes, nil
}

// Systems are the words that SystemMark stands for.
var Systems = []string{"macos", "linux"}

// Matches is true when name is the file of the list on one of the systems.
func (s Spec) Matches(name string) bool {
	for _, system := range Systems {
		if s.Name(system) == name {
			return true
		}
	}
	return false
}

// known holds the lists of the modules of rigz, by the id of their owner.
var known = map[string][]Spec{}

// Register records the lists of a module of rigz, so that the check and the
// summary of an overlay know which of its data files change one.
func Register(owner string, specs []Spec) {
	if len(specs) > 0 {
		known[owner] = specs
	}
}

// Found is a data file of an overlay module that changes a list.
type Found struct {
	Owner string
	Spec  Spec
	// Name is the file name, in the data folder of the overlay module.
	Name string
}

// Find lists the data files that change a list of a module in uses.
func Find(names, uses []string) []Found {
	var out []Found
	for _, owner := range uses {
		for _, spec := range known[owner] {
			for _, name := range names {
				if spec.Matches(name) {
					out = append(out, Found{Owner: owner, Spec: spec, Name: name})
				}
			}
		}
	}
	return out
}

// Unclaimed lists the data files that have the name of a list of a module
// that uses does not name: rigz does not read such a file, so its author
// would wait for an effect that never comes. Owner is the module to name.
func Unclaimed(names, uses []string) []Found {
	var out []Found
	owners := make([]string, 0, len(known))
	for owner := range known {
		owners = append(owners, owner)
	}
	sort.Strings(owners)
	for _, owner := range owners {
		if slices.Contains(uses, owner) {
			continue
		}
		for _, spec := range known[owner] {
			for _, name := range names {
				if spec.Matches(name) {
					out = append(out, Found{Owner: owner, Spec: spec, Name: name})
				}
			}
		}
	}
	return out
}

// Seen remembers, for every entry of rigz that an overlay put its own in the
// place of, what the entry of rigz was then. It tells an author that the entry
// of rigz changed since: their copy does not have the change.
type Seen map[string]SeenEntry

// SeenEntry holds the hash of the entry of rigz and of the entry of the
// overlay, at the time the overlay entry was first read in this form.
type SeenEntry struct {
	Base string `json:"base"`
	Mine string `json:"mine"`
}

// Stale records the pair and is true when the entry of rigz differs from the
// one that was there when the overlay entry was first read. A changed overlay
// entry starts again: its author has looked at it.
func (s Seen) Stale(origin, key string, base, mine []byte) bool {
	if s == nil {
		return false
	}
	id := origin + "\t" + key
	hb, hm := sum(base), sum(mine)
	if e, ok := s[id]; ok && e.Mine == hm {
		return e.Base != hb
	}
	s[id] = SeenEntry{Base: hb, Mine: hm}
	return false
}

// StaleNote is the line for an entry that Stale reports.
func StaleNote(file, key string) string {
	return fmt.Sprintf("%s: the entry %q of rigz changed since this file put its own in its place; compare the two, then change or remove yours", file, key)
}

func sum(data []byte) string {
	h := sha256.Sum256(data)
	return hex.EncodeToString(h[:8])
}
