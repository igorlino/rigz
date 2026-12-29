package engine

import (
	"sort"
	"strings"
)

// OldPrefix and NewPrefix are the starts of the variable names of the old tool
// and of rigz. docs/design.md, "Migration from the old tool": an old name is
// still read, with a warning that names the new one.
const (
	OldPrefix = "TZ_"
	NewPrefix = "RIGZ_"
)

// OldNames are the variables that a script read under the old prefix, without
// the prefix. A name that is not here was never a setting of the old tool, so
// rigz does not take it over.
var OldNames = []string{
	"7Z_PASSWORD",
	"BASH_CANDIDATES",
	"BASH_REEXEC",
	"DOCTOR_SKIP_SBX",
	"EXTERNAL_SKILLS_FILE",
	"KVM_DEVICE",
	"MAS_READY",
	"MCP_MANIFEST",
	"MCP_SKILL_VERSION",
	"MCP_TEST_TIMEOUT",
	"PHONE_FREE_BYTES",
	"PHONE_MNT_ROOT",
	"PHONE_MOUNT_CHECK_CMD",
	"PHONE_PROBE_CMD",
	"PHONE_PROFILES",
	"PHONE_RCLONE",
	"PHONE_STATE_DIR",
	"PHONE_WATCH_INTERVAL",
	"PIP_PYTHONS",
	"RTK_BRIEF",
	"SETUP_SKIP_INSTALLS",
	"SKILLEVAL_IMAGE",
	"SKILLEVAL_TRIAGE",
	"SKIP_LIVE_TLS",
	"SYS_CERT_PEM",
	"TEST_OLD_BASH",
	"TMP_FACTS_CMD",
}

// OldEnv finds the old names in an environment. add holds NAME=value with the
// new name, for each old name whose new name is not set; old holds those old
// names, sorted.
func OldEnv(environ []string) (add, old []string) {
	have := map[string]string{}
	for _, kv := range environ {
		name, value, _ := strings.Cut(kv, "=")
		have[name] = value
	}
	for _, n := range OldNames {
		value, ok := have[OldPrefix+n]
		if !ok {
			continue
		}
		if _, set := have[NewPrefix+n]; set {
			continue
		}
		add = append(add, NewPrefix+n+"="+value)
		old = append(old, OldPrefix+n)
	}
	sort.Strings(old)
	return add, old
}
