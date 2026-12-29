// Package platform names the system rigz runs on, with the same words as
// lib/platform.sh: "macos" and "linux".
package platform

import (
	"os"
	"runtime"
	"strings"
)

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

// What a machine can have beyond its system, with the words of the "host"
// field of a manifest.
const (
	// WindowsHost is a Windows behind the Linux: WSL2. Its programs are
	// called as *.exe, and its apps are those of the desktop.
	WindowsHost = "windows"
	// Desktop is a screen for apps with a window. A server, a container and a
	// CI runner have none.
	Desktop = "desktop"
)

// HostNeeds are the words that "host" takes.
var HostNeeds = []string{WindowsHost, Desktop}

// Host lists what the machine has of HostNeeds. RIGZ_PLATFORM_WSL and
// RIGZ_PLATFORM_DESKTOP (1 or 0) replace the probes, for tests; the scripts
// honour the same variables (lib/platform.sh).
func Host(getenv func(string) string) []string {
	system := OS(getenv)
	windows := false
	switch v := getenv("RIGZ_PLATFORM_WSL"); {
	case v != "":
		windows = v == "1"
	case system == Linux:
		windows = getenv("WSL_DISTRO_NAME") != "" || getenv("WSL_INTEROP") != "" || kernelOfWSL()
	}
	desktop := false
	switch v := getenv("RIGZ_PLATFORM_DESKTOP"); {
	case v != "":
		desktop = v == "1"
	default:
		desktop = system == MacOS || windows || getenv("DISPLAY") != "" || getenv("WAYLAND_DISPLAY") != ""
	}
	var out []string
	if windows {
		out = append(out, WindowsHost)
	}
	if desktop {
		out = append(out, Desktop)
	}
	return out
}

// kernelOfWSL reads the name of the kernel, as platform_is_wsl does.
func kernelOfWSL() bool {
	data, err := os.ReadFile("/proc/version")
	if err != nil {
		return false
	}
	version := string(data)
	return strings.Contains(strings.ToLower(version), "microsoft") || strings.Contains(version, "WSL")
}

// HostReason says what a machine lacks, for a need that Host does not list.
func HostReason(need string) string {
	switch need {
	case WindowsHost:
		return "needs a Windows host (WSL2), and this machine has none"
	case Desktop:
		return "needs a desktop, and this machine has none"
	}
	return "needs " + need + ", which is not a thing that rigz knows"
}

// Lacks is the first of needs that have does not hold, or "".
func Lacks(needs, have []string) string {
	for _, need := range needs {
		found := false
		for _, h := range have {
			if h == need {
				found = true
			}
		}
		if !found {
			return need
		}
	}
	return ""
}
