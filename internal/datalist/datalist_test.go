package datalist

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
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

// A key is one name: a script uses it as an argument and as a part of a path.
func TestKeysThatAreNotOneNameAreRefused(t *testing.T) {
	spec := Spec{File: "list.json", Key: "name"}
	for _, key := range []string{"a/b", "zz/../../../Documents", "..", "a..b", "-x", ".hidden", "a b"} {
		body := `{"entries":[{"name":` + strconv.Quote(key) + `}]}`
		if problems := Check(spec, extra("one", body)); len(problems) == 0 {
			t.Errorf("the key %q was accepted", key)
		}
		if problems := Check(spec, extra("one", `{"skip":[`+strconv.Quote(key)+`]}`)); len(problems) == 0 {
			t.Errorf("the key %q in skip was accepted", key)
		}
	}
}

// An entry without the key is named by the second field: an entry of the
// external skills without a name stands for a whole repository.
func TestAnEntryWithoutTheKeyIsNamedByTheSecondField(t *testing.T) {
	spec := Spec{File: "s.json", At: "skills", Key: "name", KeyOr: "repo", Required: []string{"repo"}}
	base := `{"skills":[{"repo":"o/all"},{"name":"one","repo":"o/all","optional":true},{"repo":"o/gone"},{"name":"two","repo":"o/two"}]}`
	out, notes, err := Merge(spec, []byte(base), []Extra{extra("one",
		`{"entries":[{"repo":"o/all","except":["x"]},{"repo":"mine/skills"},{"name":"three","repo":"o/all"}],"skip":["o/gone","two"]}`)}, nil)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"skills":[{"except":["x"],"repo":"o/all"},{"name":"one","optional":true,"repo":"o/all"},{"repo":"mine/skills"},{"name":"three","repo":"o/all"}]}`
	if got := strings.Join(strings.Fields(string(out)), ""); got != want {
		t.Errorf("got  %s\nwant %s", got, want)
	}
	if len(notes) != 0 {
		t.Errorf("notes: %q", notes)
	}
	keys, err := Keys(spec, out)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(keys, " "); got != "mine/skills o/all one three" {
		t.Errorf("keys: %s", got)
	}
	for name, body := range map[string]string{
		"a repository that is one name":   `{"entries":[{"repo":"alone"}]}`,
		"a repository above its folder":   `{"entries":[{"repo":"o/../x"}]}`,
		"a repository that is an address": `{"entries":[{"repo":"https://github.com/o/r"}]}`,
		"a repository twice":              `{"entries":[{"repo":"o/r"},{"repo":"o/r"}]}`,
		"a name that is not a text":       `{"entries":[{"name":7,"repo":"o/r"}]}`,
		"an empty name":                   `{"entries":[{"name":"","repo":"o/r"}]}`,
		"a name with a folder":            `{"entries":[{"name":"a/b","repo":"o/r"}]}`,
		"no name and no repository":       `{"entries":[{"for":"nothing"}]}`,
		"a repository in both parts":      `{"entries":[{"repo":"o/r"}],"skip":["o/r"]}`,
	} {
		if problems := Check(spec, extra("one", body)); len(problems) == 0 {
			t.Errorf("%s was accepted", name)
		}
	}
	// Without the second field a key is one name, in "skip" too.
	if problems := Check(Spec{File: "l.json", Key: "name"}, extra("one", `{"skip":["o/r"]}`)); len(problems) == 0 {
		t.Error("a key with a folder was accepted in the skip of a list with one key field")
	}
}

// What a script of the owner reads from an entry is checked before any use.
func TestEntriesOfAnOverlayAreChecked(t *testing.T) {
	spec := Spec{File: "list.json", Key: "key", Required: []string{"id", "category"}}
	for name, body := range map[string]string{
		"a missing field":         `{"entries":[{"key":"a","id":"x.y"}]}`,
		"an empty field":          `{"entries":[{"key":"a","id":"x.y","category":" "}]}`,
		"a field of a wrong kind": `{"entries":[{"key":"a","id":7,"category":"c"}]}`,
		"a text like an option":   `{"entries":[{"key":"a","id":"--force","category":"c"}]}`,
		"a tab in a text":         `{"entries":[{"key":"a","id":"x.y","category":"c","note":"a\tb"}]}`,
		"a line end, nested":      `{"entries":[{"key":"a","id":"x.y","category":"c","more":["a\nb"]}]}`,
		"text after the document": `{"entries":[]} {"entries":[]}`,
		"entries twice":           `{"entries":[],"entries":[{"key":"a","id":"x.y","category":"c"}]}`,
	} {
		if problems := Check(spec, extra("one", body)); len(problems) == 0 {
			t.Errorf("%s was accepted", name)
		}
	}
	if problems := Check(spec, extra("one", `{"entries":[{"key":"a","id":"x.y","category":"c"}]}`)); len(problems) != 0 {
		t.Errorf("a good entry: %q", problems)
	}
	// The members of an object list: a name that is there twice is a fault, and
	// a text of such an entry may start with "-", as an argument of a server does.
	obj := Spec{File: "mcp.json", At: "bundles"}
	if problems := Check(obj, extra("one", `{"entries":{"a":{"args":["-y"]},"a":{}}}`)); len(problems) == 0 {
		t.Error("a bundle that is there twice was accepted")
	}
	if problems := Check(obj, extra("one", `{"entries":{"a":{"args":["-y"],"flag":"-v"}}}`)); len(problems) != 0 {
		t.Errorf("a bundle with arguments: %q", problems)
	}
}

// The file name of a list is one plain name, and the lists of rigz have
// names that differ: a script finds its list by the name alone.
func TestTheListsOfRigz(t *testing.T) {
	for _, bad := range []string{"../x", "a/b", "..", "", "<system>", "a<system>b<system>"} {
		if (Spec{File: bad}).ValidFile() == nil {
			t.Errorf("the file name %q was accepted", bad)
		}
	}
	manifests, _ := filepath.Glob("../../modules/*/module.json")
	if len(manifests) == 0 {
		t.Fatal("no manifest found")
	}
	owner := map[string]string{}
	for _, file := range manifests {
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		var m struct {
			ID    string `json:"id"`
			Lists []Spec `json:"lists"`
		}
		if err := json.Unmarshal(data, &m); err != nil {
			t.Fatalf("%s: %v", file, err)
		}
		for _, spec := range m.Lists {
			if err := spec.ValidFile(); err != nil {
				t.Errorf("%s: %v", m.ID, err)
			}
			if other, taken := owner[spec.File]; taken {
				t.Errorf("%s and %s both name the list %s", other, m.ID, spec.File)
			}
			owner[spec.File] = m.ID
		}
	}
	if len(owner) < 5 {
		t.Errorf("only %d lists found", len(owner))
	}
}
