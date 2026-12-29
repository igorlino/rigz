package registry

import (
	"fmt"
	"regexp"
	"slices"
)

// commandName is what the command name of an overlay may be: a short word that
// is safe as a file name and as a word of a shell.
var commandName = regexp.MustCompile(`^[a-z][a-z0-9-]{1,23}$`)

// reservedCommands are names that an overlay cannot take: those of rigz and of
// the programs that it is built on.
var reservedCommands = []string{"rigz", "just", "justz", "jz"}

// HelpSuffix is what justz adds to a command name for the second name that
// shows the help of one command, as in "acmeh".
const HelpSuffix = "h"

// ValidCommandName says what is wrong with the command name of an overlay.
func ValidCommandName(name string) error {
	switch {
	case !commandName.MatchString(name):
		return fmt.Errorf("the command name %q must match %s", name, commandName)
	case slices.Contains(reservedCommands, name):
		return fmt.Errorf("the command name %q is taken by rigz or by a program that it uses", name)
	}
	for _, taken := range reservedCommands {
		if name == taken+HelpSuffix || name+HelpSuffix == taken {
			return fmt.Errorf("the command name %q is too close to %q: its help name would meet it", name, taken)
		}
	}
	return nil
}
