package datalist

import (
	"bytes"
	"encoding/json"
	"fmt"
	"regexp"
	"sort"
)

// textEntry is a line of a list of lines that names what is installed:
// its kind and its name.
var textEntry = regexp.MustCompile(`^\s*(brew|cask|mas|vscode)\s+"([^"]+)"`)

// Keys lists the keys of the entries of a list, sorted. The key of a line is
// its kind and its name, as in "brew:jq".
func Keys(spec Spec, data []byte) ([]string, error) {
	entries, err := Entries(spec, data)
	if err != nil {
		return nil, err
	}
	keys := make([]string, 0, len(entries))
	for key := range entries {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys, nil
}

// Entries gives the entries of a list by their keys. The entry of a line is
// the line, as a JSON text.
func Entries(spec Spec, data []byte) (map[string]json.RawMessage, error) {
	entries := map[string]json.RawMessage{}
	raw := func(v any) json.RawMessage {
		out, _ := json.Marshal(v)
		return out
	}
	if spec.Text {
		for _, line := range bytes.Split(data, []byte("\n")) {
			if m := textEntry.FindSubmatch(line); m != nil {
				entries[string(m[1])+":"+string(m[2])] = raw(string(bytes.TrimSpace(line)))
			}
		}
		return entries, nil
	}
	var root any
	if err := json.Unmarshal(data, &root); err != nil {
		return nil, fmt.Errorf("the list is not JSON: %w", err)
	}
	node := root
	if spec.At != "" {
		holder, ok := root.(map[string]any)
		if !ok {
			return nil, fmt.Errorf("the list has no %q", spec.At)
		}
		node = holder[spec.At]
	}
	switch list := node.(type) {
	case map[string]any:
		if spec.Key != "" {
			return nil, fmt.Errorf("the list is not an array")
		}
		for key, entry := range list {
			entries[key] = raw(entry)
		}
	case []any:
		if spec.Key == "" {
			return nil, fmt.Errorf("the list is not an object")
		}
		for _, entry := range list {
			fields, _ := entry.(map[string]any)
			if key, ok := fields[spec.Key].(string); ok && key != "" {
				entries[key] = raw(entry)
			}
		}
	default:
		return nil, fmt.Errorf("the list has no entries")
	}
	return entries, nil
}

// Left remembers what left a list: Known holds the entries of the list at the
// last run, and Left each entry that was in the list once and is not any
// more, as it last was, with the day rigz first missed it. A key that comes
// back leaves Left.
//
// The owner of the list reads Left: what is in it and still installed is what
// its check names and what its command removes after a question.
type Left struct {
	Known map[string]json.RawMessage `json:"known"`
	Left  map[string]LeftEntry       `json:"left"`
}

// LeftEntry is an entry that left a list.
type LeftEntry struct {
	Since string          `json:"since"`
	Entry json.RawMessage `json:"entry"`
}

// Forget takes out of Left the keys that rigz renamed to a key that the list
// has: what the old key installed is still in the list, under its new name.
func (l *Left) Forget(renamed map[string]string, entries map[string]json.RawMessage) bool {
	changed := false
	for old, now := range renamed {
		if _, left := l.Left[old]; !left {
			continue
		}
		if _, has := entries[now]; has {
			delete(l.Left, old)
			changed = true
		}
	}
	return changed
}

// Update takes the entries of the list as it is now and says whether the
// record changed. The first run records them and finds nothing: rigz does not
// know what was in the list before it looked.
func (l *Left) Update(entries map[string]json.RawMessage, today string) bool {
	if l.Left == nil {
		l.Left = map[string]LeftEntry{}
	}
	changed := false
	for key, entry := range l.Known {
		if _, now := entries[key]; now {
			continue
		}
		if _, ok := l.Left[key]; !ok {
			l.Left[key] = LeftEntry{Since: today, Entry: entry}
			changed = true
		}
	}
	for key := range entries {
		if _, ok := l.Left[key]; ok {
			delete(l.Left, key)
			changed = true
		}
	}
	same := len(l.Known) == len(entries)
	for key, entry := range entries {
		same = same && bytes.Equal(l.Known[key], entry)
	}
	if !same || l.Known == nil {
		l.Known = entries
		changed = true
	}
	return changed
}
