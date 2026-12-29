package platform

import "testing"

func TestOS(t *testing.T) {
	if got := OS(func(string) string { return "linux" }); got != Linux {
		t.Errorf("with the override: %q, want %q", got, Linux)
	}
	got := OS(func(string) string { return "" })
	if got != MacOS && got != Linux {
		t.Errorf("without the override: %q, want macos or linux", got)
	}
}
