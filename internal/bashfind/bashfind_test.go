package bashfind

import (
	"errors"
	"testing"
)

func finder(env map[string]string, onPath string, versions map[string]int) Finder {
	return Finder{
		Getenv: func(k string) string { return env[k] },
		LookPath: func(string) (string, error) {
			if onPath == "" {
				return "", errors.New("not found")
			}
			return onPath, nil
		},
		Major: func(path string) (int, error) {
			v, ok := versions[path]
			if !ok {
				return 0, errors.New("no such file")
			}
			return v, nil
		},
	}
}

func TestFind(t *testing.T) {
	cases := []struct {
		name     string
		env      map[string]string
		onPath   string
		versions map[string]int
		want     string
	}{
		{"bash 5 on PATH", nil, "/usr/bin/bash", map[string]int{"/usr/bin/bash": 5}, "/usr/bin/bash"},
		{"old bash on PATH, Homebrew has bash 5", nil, "/bin/bash", map[string]int{"/bin/bash": 3, "/opt/homebrew/bin/bash": 5}, "/opt/homebrew/bin/bash"},
		{"no bash on PATH, Homebrew on Linux", nil, "", map[string]int{"/home/linuxbrew/.linuxbrew/bin/bash": 5}, "/home/linuxbrew/.linuxbrew/bin/bash"},
		{"RIGZ_BASH wins", map[string]string{"RIGZ_BASH": "/x/bash"}, "/usr/bin/bash", map[string]int{"/usr/bin/bash": 5, "/x/bash": 6}, "/x/bash"},
		{"an old RIGZ_BASH is not replaced", map[string]string{"RIGZ_BASH": "/bin/bash"}, "/usr/bin/bash", map[string]int{"/usr/bin/bash": 5, "/bin/bash": 3}, ""},
		{"only old bash", nil, "/bin/bash", map[string]int{"/bin/bash": 3}, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := finder(c.env, c.onPath, c.versions).Find()
			if got != c.want {
				t.Errorf("got %q, want %q", got, c.want)
			}
			if (c.want == "") != errors.Is(err, ErrNotFound) {
				t.Errorf("error %v for result %q", err, got)
			}
		})
	}
}

// The real probe reads the version of the bash that runs the tests' machine.
func TestMajorOfRealBash(t *testing.T) {
	path, err := Default(func(string) string { return "" }).LookPath("bash")
	if err != nil {
		t.Skip("no bash on PATH")
	}
	v, err := major(path)
	if err != nil || v < 3 {
		t.Errorf("major(%s) = %d, %v", path, v, err)
	}
}
