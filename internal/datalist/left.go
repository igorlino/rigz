package datalist

import (
	"bytes"
	"encoding/json"
	"fmt"
	"regexp"
	"slices"
	"sort"
)

// textEntry is a line of a list of lines that names what is installed:
// its kind and its name.
var textEntry = regexp.MustCompile(`^\s*(brew|cask|mas|vscode)\s+"([^"]+)"`)

// Keys lists the keys of the entries of a list, sorted. The key of a line is
// its kind and its name, as in "brew:jq".
func Keys(spec Spec, data []byte) ([]string, error) {
	keys := []string{}
	if spec.Text {
		for _, line := range bytes.Split(data, []byte("\n")) {
			if m := textEntry.FindSubmatch(line); m != nil {
				keys = append(keys, string(m[1])+":"+string(m[2]))
			}
		}
		sort.Strings(keys)
		return slices.Compact(keys), nil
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
		for key := range list {
			keys = append(keys, key)
		}
	case []any:
		if spec.Key == "" {
			return nil, fmt.Errorf("the list is not an object")
		}
		for _, entry := range list {
			fields, _ := entry.(map[string]any)
			if key, ok := fields[spec.Key].(string); ok && key != "" {
				keys = append(keys, key)
			}
		}
	default:
		return nil, fmt.Errorf("the list has no entries")
	}
	sort.Strings(keys)
	return slices.Compact(keys), nil
}

// Left remembers what left a list: Known holds the keys of the list at the
// last run, and Left each key that was in the list once and is not any more,
// with the day rigz first missed it. A key that comes back leaves Left.
//
// The owner of the list reads Left: what is in it and still installed is what
// its check names and what its command removes after a question.
type Left struct {
	Known []string          `json:"known"`
	Left  map[string]string `json:"left"`
}

// Update takes the keys of the list as it is now and says whether the record
// changed. The first run records the keys and finds nothing: rigz does not
// know what was in the list before it looked.
func (l *Left) Update(keys []string, today string) bool {
	if l.Left == nil {
		l.Left = map[string]string{}
	}
	changed := false
	for _, key := range l.Known {
		if _, ok := l.Left[key]; !ok && !slices.Contains(keys, key) {
			l.Left[key] = today
			changed = true
		}
	}
	for _, key := range keys {
		if _, ok := l.Left[key]; ok {
			delete(l.Left, key)
			changed = true
		}
	}
	if !slices.Equal(l.Known, keys) {
		l.Known = slices.Clone(keys)
		changed = true
	}
	return changed
}
