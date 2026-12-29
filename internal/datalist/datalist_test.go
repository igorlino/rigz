package datalist

import (
	"encoding/json"
	"strings"
	"testing"
)

func extra(overlay, body string) Extra {
	return Extra{Overlay: overlay, Module: "m", File: overlay + "/data/list.json", Data: []byte(body)}
}

func TestMergeListByKey(t *testing.T) {
	spec := Spec{File: "list.json", Key: "key"}
	base := `[{"key":"a","id":"x.a"},{"key":"b","id":"x.b"},{"key":"c","id":"x.c"}]`
	out, notes, err := Merge(spec, []byte(base), []Extra{
		extra("one", `{"entries":[{"key":"b","id":"mine.b"},{"key":"d","id":"x.d"}],"skip":["a"]}`),
		// The second overlay may not change what the first brought.
		extra("two", `{"entries":[{"key":"d","id":"other.d"},{"key":"e","id":"x.e"}],"skip":["b"]}`),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	var got []map[string]string
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatal(err)
	}
	var flat []string
	for _, e := range got {
		flat = append(flat, e["key"]+"="+e["id"])
	}
	if want := "b=mine.b c=x.c d=x.d e=x.e"; strings.Join(flat, " ") != want {
		t.Errorf("got %v, want %s", flat, want)
	}
	if len(notes) != 2 || !strings.Contains(notes[0], `"b" comes from one/m already`) || !strings.Contains(notes[1], `"d" comes from one/m already`) {
		t.Errorf("notes: %q", notes)
	}
}

func TestMergeObjectAndNestedList(t *testing.T) {
	out, _, err := Merge(Spec{File: "mcp.json", At: "bundles"}, []byte(`{"agents":{"x":1},"bundles":{"a":{"v":1},"b":{"v":2}}}`),
		[]Extra{extra("one", `{"entries":{"c":{"v":3},"a":{"v":9}},"skip":["b"]}`)}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(strings.Fields(string(out)), ""); got != `{"agents":{"x":1},"bundles":{"a":{"v":9},"c":{"v":3}}}` {
		t.Errorf("object list: %s", got)
	}
	out, _, err = Merge(Spec{File: "s.json", At: "skills", Key: "name"}, []byte(`{"$comment":"c","skills":[{"name":"a"}]}`),
		[]Extra{extra("one", `{"entries":[{"name":"b","repo":"o/r"}]}`)}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(strings.Fields(string(out)), ""); got != `{"$comment":"c","skills":[{"name":"a"},{"name":"b","repo":"o/r"}]}` {
		t.Errorf("nested list: %s", got)
	}
}

func TestAFaultyFileIsLeftOutWhole(t *testing.T) {
	spec := Spec{File: "list.json", Key: "key"}
	base := `[{"key":"a"}]`
	for name, body := range map[string]string{
		"an unknown member": `{"entries":[],"extra":1}`,
		"no key":            `{"entries":[{"id":"x"}]}`,
		"a bad key":         `{"entries":[{"key":"a; rm -rf"}]}`,
		"a key twice":       `{"entries":[{"key":"z"},{"key":"z"}]}`,
		"add and skip":      `{"entries":[{"key":"a"}],"skip":["a"]}`,
		"not JSON":          `brew "x"`,
	} {
		out, notes, err := Merge(spec, []byte(base), []Extra{extra("one", body)}, nil)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if got := strings.Join(strings.Fields(string(out)), ""); got != `[{"key":"a"}]` || len(notes) != 1 || !strings.Contains(notes[0], "is left out") {
			t.Errorf("%s: list %s, notes %q", name, got, notes)
		}
	}
	if problems := Check(spec, extra("one", `{"entries":[{"id":"x"}]}`)); len(problems) != 1 {
		t.Errorf("Check: %q", problems)
	}
	if problems := Check(spec, extra("one", `{"entries":[{"key":"ok"}],"skip":["anything"]}`)); len(problems) != 0 {
		t.Errorf("Check of a good file: %q", problems)
	}
}

func TestMergeText(t *testing.T) {
	spec := Spec{File: "Brewfile.<system>", Text: true}
	if spec.Name("macos") != "Brewfile.macos" {
		t.Errorf("name: %s", spec.Name("macos"))
	}
	base := "brew \"jq\"\ncask \"ghostty\"\n"
	out, notes, err := Merge(spec, []byte(base), []Extra{
		extra("one", "# mine\nbrew \"ripgrep\"\nbrew \"jq\"\nmas \"Xcode\", id: 497799835\ncask \"a\", args: [\"no-quarantine\"]\n"),
		extra("two", "brew \"x\"; system \"rm -rf /\"\n"),
		extra("three", "brew \"ripgrep\"\n"),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	want := base + "\n# From the overlay one/m\nbrew \"ripgrep\"\nmas \"Xcode\", id: 497799835\ncask \"a\", args: [\"no-quarantine\"]\n"
	if string(out) != want {
		t.Errorf("got:\n%s\nwant:\n%s", out, want)
	}
	if len(notes) != 1 || !strings.Contains(notes[0], "two/data/list.json is left out") {
		t.Errorf("notes: %q", notes)
	}
	for _, bad := range []string{`brew "x" if true`, `system "id"`, `brew "x", restart_service: true`, "cask `id`", `brew "$(id)"`} {
		if linePattern.MatchString(bad) {
			t.Errorf("the line %q must not pass", bad)
		}
	}
}

// A key in "skip" that the list no longer has is a note, and the rest of the
// file still counts: the list of rigz changes between versions.
func TestSkipOfAGoneKeyIsANote(t *testing.T) {
	out, notes, err := Merge(Spec{File: "list.json", Key: "key"}, []byte(`[{"key":"a"}]`),
		[]Extra{extra("one", `{"entries":[{"key":"z"}],"skip":["gone","a"]}`)}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(strings.Fields(string(out)), ""); got != `[{"key":"z"}]` {
		t.Errorf("list: %s", got)
	}
	if len(notes) != 1 || !strings.Contains(notes[0], `"skip" names "gone", which the list does not have`) {
		t.Errorf("notes: %q", notes)
	}
}

// An entry of rigz that changes under the entry of an overlay is named, until
// the author changes their entry.
func TestAnOverrideOfAChangedEntryIsNamed(t *testing.T) {
	spec := Spec{File: "list.json", Key: "key"}
	mine := []Extra{extra("one", `{"entries":[{"key":"a","id":"mine"}]}`)}
	seen := Seen{}
	if _, notes, _ := Merge(spec, []byte(`[{"key":"a","id":"v1"}]`), mine, seen); len(notes) != 0 {
		t.Fatalf("the first read: %q", notes)
	}
	if _, notes, _ := Merge(spec, []byte(`[{"id":"v1","key":"a"}]`), mine, seen); len(notes) != 0 {
		t.Errorf("the same entry in another order of fields: %q", notes)
	}
	_, notes, _ := Merge(spec, []byte(`[{"key":"a","id":"v2"}]`), mine, seen)
	if len(notes) != 1 || !strings.Contains(notes[0], `the entry "a" of rigz changed since`) {
		t.Errorf("after a change of rigz: %q", notes)
	}
	if _, again, _ := Merge(spec, []byte(`[{"key":"a","id":"v2"}]`), mine, seen); len(again) != 1 {
		t.Errorf("the note must stay until the author acts: %q", again)
	}
	changed := []Extra{extra("one", `{"entries":[{"key":"a","id":"mine, looked at v2"}]}`)}
	if _, notes, _ := Merge(spec, []byte(`[{"key":"a","id":"v2"}]`), changed, seen); len(notes) != 0 {
		t.Errorf("after the author changed the entry: %q", notes)
	}
}
