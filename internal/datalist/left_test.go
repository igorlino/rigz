package datalist

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
)

func TestKeys(t *testing.T) {
	cases := []struct {
		name string
		spec Spec
		data string
		want []string
	}{
		{"array with a key", Spec{At: "extensions", Key: "id"}, `{"extensions":[{"id":"b.b"},{"id":"a.a"},{"name":"no id"}]}`, []string{"a.a", "b.b"}},
		{"object", Spec{At: "skills"}, `{"skills":{"two":{},"one":{}}}`, []string{"one", "two"}},
		{"the document itself", Spec{}, `{"x":{}}`, []string{"x"}},
		{"lines", Spec{Text: true}, "tap \"a/b\"\nbrew \"jq\"\n# brew \"no\"\ncask \"ghostty\", greedy: true\nbrew \"jq\"\n", []string{"brew:jq", "cask:ghostty"}},
	}
	for _, c := range cases {
		got, err := Keys(c.spec, []byte(c.data))
		if err != nil || !slices.Equal(got, c.want) {
			t.Errorf("%s: got %v, %v; want %v", c.name, got, err, c.want)
		}
	}
	if _, err := Keys(Spec{At: "x", Key: "id"}, []byte(`{"x":{}}`)); err == nil {
		t.Error("an object where the spec names an array must fail")
	}
	if _, err := Keys(Spec{}, []byte(`not json`)); err == nil {
		t.Error("a file that is not JSON must fail")
	}
}

func TestLeftUpdate(t *testing.T) {
	list := func(keys ...string) map[string]json.RawMessage {
		out := map[string]json.RawMessage{}
		for _, key := range keys {
			out[key] = json.RawMessage(`{"id":"` + key + `.id"}`)
		}
		return out
	}
	var l Left
	if !l.Update(list("a", "b"), "d1") || len(l.Left) != 0 {
		t.Fatalf("the first run records the entries and finds nothing: %+v", l)
	}
	if l.Update(list("a", "b"), "d2") {
		t.Fatal("the same entries change nothing")
	}
	l.Update(list("a"), "d2")
	if l.Left["b"].Since != "d2" || string(l.Left["b"].Entry) != `{"id":"b.id"}` {
		t.Fatalf("b left on d2, with its entry: %+v", l)
	}
	l.Update(list("a"), "d3")
	if l.Left["b"].Since != "d2" {
		t.Fatalf("the day of leaving stays: %+v", l)
	}
	l.Update(list("a", "b", "c"), "d4")
	if _, still := l.Left["b"]; still {
		t.Fatalf("a key that comes back leaves the record: %+v", l)
	}
	l.Update(list(), "d5")
	if len(l.Left) != 3 || l.Left["c"].Since != "d5" {
		t.Fatalf("an empty list leaves all three: %+v", l)
	}
	changed := list("a")
	changed["a"] = json.RawMessage(`{"id":"other"}`)
	l.Update(list("a"), "d6")
	if !l.Update(changed, "d7") || string(l.Known["a"]) != `{"id":"other"}` {
		t.Fatalf("an entry that changes is recorded as it is now: %+v", l)
	}
}

func TestRenamed(t *testing.T) {
	spec := Spec{At: "skills", Key: "name", Renamed: map[string]string{"old": "new"}}
	base := []byte(`{"skills":[{"name":"new","repo":"a/b"}]}`)
	skip := Extra{Overlay: "o", Module: "m", File: "f.json", Data: []byte(`{"skip":["old"]}`)}
	_, notes, err := Merge(spec, base, []Extra{skip}, Seen{})
	if err != nil || len(notes) != 1 || !strings.Contains(notes[0], `which is "new" in rigz now`) {
		t.Fatalf("a skip of a renamed key names the new key: %v %v", notes, err)
	}
	over := Extra{Overlay: "o", Module: "m", File: "f.json", Data: []byte(`{"entries":[{"name":"old","repo":"c/d"}]}`)}
	merged, notes, err := Merge(spec, base, []Extra{over}, Seen{})
	keys, _ := Keys(spec, merged)
	if err != nil || len(notes) != 1 || !strings.Contains(notes[0], "added beside it") || !slices.Equal(keys, []string{"new", "old"}) {
		t.Fatalf("an entry under a renamed key is added, with a note: %v %v %v", keys, notes, err)
	}

	l := Left{}
	was, _ := Entries(Spec{At: "skills", Key: "name"}, []byte(`{"skills":[{"name":"old","repo":"a/b"},{"name":"other","repo":"a/b"}]}`))
	now, _ := Entries(spec, base)
	l.Update(was, "d1")
	l.Update(now, "d2")
	if !l.Forget(spec.Renamed, now) {
		t.Fatal("a renamed key is forgotten")
	}
	if _, left := l.Left["old"]; left || l.Left["other"].Since != "d2" {
		t.Fatalf("a renamed key has not left, and another one has: %+v", l.Left)
	}
}
