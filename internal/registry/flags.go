package registry

import (
	"fmt"
	"strings"
)

// reserved holds the flags that mean the same in every command: the letter
// and the name go together, and a command cannot give either another meaning.
var reserved = map[string]string{
	"h": "help",
	"n": "dry-run",
	"j": "json",
	"y": "yes",
	"q": "quiet",
	"v": "verbose",
	"c": "check",
}

// ReservedFlagProblem says what is wrong with the name of an arg, such as
// "-n, --name <app>", when it uses a reserved letter or a reserved name with
// another meaning. It returns "" for a name that is in order.
func ReservedFlagProblem(name string) string {
	var short, long string
	for _, part := range strings.Split(name, ",") {
		word := strings.Fields(strings.TrimSpace(part))
		if len(word) == 0 {
			continue
		}
		switch {
		case strings.HasPrefix(word[0], "--"):
			long = strings.TrimPrefix(word[0], "--")
		case strings.HasPrefix(word[0], "-") && len(word[0]) == 2:
			short = word[0][1:]
		}
	}
	if want, ok := reserved[short]; ok && long != want {
		return fmt.Sprintf("-%s is reserved for --%s", short, want)
	}
	for letter, want := range reserved {
		if long == want && short != "" && short != letter {
			return fmt.Sprintf("--%s is reserved for -%s", want, letter)
		}
	}
	return ""
}
