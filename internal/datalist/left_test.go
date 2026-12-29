package datalist

import (
	"slices"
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
	var l Left
	if !l.Update([]string{"a", "b"}, "d1") || len(l.Left) != 0 {
		t.Fatalf("the first run records the keys and finds nothing: %+v", l)
	}
	if l.Update([]string{"a", "b"}, "d2") {
		t.Fatal("the same keys change nothing")
	}
	l.Update([]string{"a"}, "d2")
	if l.Left["b"] != "d2" {
		t.Fatalf("b left on d2: %+v", l)
	}
	l.Update([]string{"a"}, "d3")
	if l.Left["b"] != "d2" {
		t.Fatalf("the day of leaving stays: %+v", l)
	}
	l.Update([]string{"a", "b", "c"}, "d4")
	if _, still := l.Left["b"]; still {
		t.Fatalf("a key that comes back leaves the record: %+v", l)
	}
	l.Update([]string{}, "d5")
	if len(l.Left) != 3 || l.Left["c"] != "d5" {
		t.Fatalf("an empty list leaves all three: %+v", l)
	}
}
