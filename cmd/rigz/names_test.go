package main

import (
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

// After an update the rigz on PATH writes the files of the command names: it
// may be newer than the running one. Without a name nothing runs.
func TestNamesAfterUpdate(t *testing.T) {
	state := t.TempDir()
	var ran [][]string
	e := env{
		lookPath: func(name string) (string, error) {
			if name == "rigz" {
				return "/new/rigz", nil
			}
			return "", errors.New("not found")
		},
		runCapture: func(argv, environ []string) ([]byte, int, error) {
			ran = append(ran, argv)
			return nil, 0, nil
		},
		environ: func() []string { return nil },
	}
	namesAfterUpdate(e, &session{state: state})
	if len(ran) != 0 {
		t.Fatalf("no name is recorded, and rigz ran %v", ran)
	}
	if err := os.WriteFile(filepath.Join(state, namesFile), []byte(`{"tz": ""}`), 0o644); err != nil {
		t.Fatal(err)
	}
	namesAfterUpdate(e, &session{state: state})
	if want := [][]string{{"/new/rigz", "overlay", "names"}}; !reflect.DeepEqual(ran, want) {
		t.Fatalf("ran %v, want %v", ran, want)
	}
}
