// Package exit holds the exit codes that every rigz command uses.
// docs/commands.md, "Exit codes", is the contract.
package exit

const (
	// OK: done, or nothing to do.
	OK = 0
	// Failed: the command failed.
	Failed = 1
	// Usage: unknown command, unknown flag, ambiguous bare name, disabled command.
	Usage = 2
	// NeedsPerson: a sign-in, a terminal or a confirmation is needed.
	NeedsPerson = 3
	// Refused: the state does not allow the command.
	Refused = 4
	// NeedsRestart: done, and a restart is needed before the result is in effect.
	NeedsRestart = 5
)
