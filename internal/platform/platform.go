// Package platform names the system rigz runs on, with the same words as
// lib/platform.sh: "macos" and "linux".
package platform

import "runtime"

// The systems rigz supports.
const (
	MacOS = "macos"
	Linux = "linux"
)

// OS returns the system. RIGZ_PLATFORM_OS overrides it, so that a test can ask
// for the other system; the scripts honour the same variable.
func OS(getenv func(string) string) string {
	if v := getenv("RIGZ_PLATFORM_OS"); v != "" {
		return v
	}
	if runtime.GOOS == "darwin" {
		return MacOS
	}
	return runtime.GOOS
}

// Arch returns the architecture, with the words of lib/platform.sh: "arm64" and
// "amd64". RIGZ_PLATFORM_ARCH overrides it, as in the scripts.
func Arch(getenv func(string) string) string {
	if v := getenv("RIGZ_PLATFORM_ARCH"); v != "" {
		return v
	}
	return runtime.GOARCH
}
