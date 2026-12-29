// Package rigz holds the files that the binary carries: the core modules, the
// shared shell library, the bootstrap scripts and the skill of the CLI. Go embeds no file from a
// parent folder, so this file is at the root of the repository.
package rigz

import "embed"

// Core is the content that rigz unpacks on the first run of a version
// (internal/coreroot). Go leaves out a file whose name starts with "." or "_";
// no file in these folders has such a name, and a test fails on one.
// .shellcheckrc is named by itself: "rigz module check" runs the shell lint of
// lib/lint on the scripts of an overlay, and the lint reads its policy there.
//
//go:embed modules lib bootstrap skills .shellcheckrc
var Core embed.FS
