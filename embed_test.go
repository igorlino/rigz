package rigz

import (
	"bytes"
	"io/fs"
	"os"
	"os/exec"
	"strings"
	"testing"
)

// Every file of the four folders is in the binary: Go leaves out a name that
// starts with "." or "_", and rigz would then run a module with a file missing.
func TestNoSkippedNames(t *testing.T) {
	for _, dir := range []string{"modules", "lib", "bootstrap", "skills"} {
		err := fs.WalkDir(os.DirFS("."), dir, func(path string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if name := d.Name(); strings.HasPrefix(name, ".") || strings.HasPrefix(name, "_") {
				t.Errorf("%s: the embed leaves out a name that starts with %q", path, name[:1])
			}
			if !d.IsDir() && !d.Type().IsRegular() {
				t.Errorf("%s: not a plain file, so it cannot be embedded", path)
			}
			if !d.IsDir() {
				if _, err := fs.Stat(Core, path); err != nil {
					t.Errorf("%s is not in the binary: %v", path, err)
				}
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
}

// Embedding drops the modes, and the unpack step sets them from the content:
// executable when the file has a shebang line. The repository follows the same
// rule, so a file has the same mode in a checkout and in an unpacked folder.
// The modes come from git, because a checkout on Windows has none.
func TestModesFollowTheShebang(t *testing.T) {
	out, err := exec.Command("git", "ls-files", "-s", "--", "modules", "lib", "bootstrap", "skills").Output()
	if err != nil {
		t.Skip("needs a git checkout")
	}
	for _, line := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		meta, path, ok := strings.Cut(line, "\t")
		if !ok {
			continue
		}
		data, err := os.ReadFile(path)
		if err != nil {
			continue // deleted in the working tree
		}
		executable := strings.HasPrefix(meta, "100755")
		shebang := bytes.HasPrefix(data, []byte("#!"))
		if executable != shebang {
			t.Errorf("%s: executable in git is %v, and a shebang line is %v", path, executable, shebang)
		}
	}
}

// The policy of the shell lint is in the binary: without it "rigz module check"
// of an installed rigz fails on every overlay, with no fault to show.
func TestCarriesThePolicyOfTheShellLint(t *testing.T) {
	if _, err := fs.Stat(Core, ".shellcheckrc"); err != nil {
		t.Fatalf("the policy of the shell lint is not in the binary: %v", err)
	}
}

// The skill of the CLI is in the binary: an installed rigz has no checkout,
// and "rigz ai skills -i" installs the skill from the unpacked files.
func TestCarriesTheSkillOfTheCLI(t *testing.T) {
	if _, err := fs.Stat(Core, "skills/rigz-cli/SKILL.md"); err != nil {
		t.Fatalf("the skill of the CLI is not in the binary: %v", err)
	}
}
