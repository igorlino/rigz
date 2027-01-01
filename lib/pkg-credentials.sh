# shellcheck shell=bash
# The extension point pkg.credentials (docs/design.md, "Extension points"): a module can bring
# the registry and credential files that a package tool needs for a private registry, such as
# ~/.netrc for Go or an .npmrc for Node. Many modules can claim the point; each one is asked.
# Sourced by the tool commands that have such files (tool go, tool node).
#
# The file ext/pkg.credentials.sh of an owner is sourced in a shell of its own, so two owners
# never share a name. It defines these functions; $1 is the tool, "go" or "node":
#
#   pkg_credentials_tools
#       Prints the tools that the module has files for, one per line.
#   pkg_credentials_check <tool>
#       Prints the state of the files as lines of a check ("  ✅  name   detail"). It returns a
#       code other than 0 when a file is missing, has the wrong mode or the wrong content.
#   pkg_credentials_write <tool>
#       Writes the files, in one step each and with mode 0600, and prints what it wrote. It
#       never prints a secret. With RIGZ_DRY_RUN=1 it prints what it would write and writes
#       nothing. A code of 3 means that a person must act first, such as a sign-in.
#
# Without an owner for a tool, the tool has no private registry and nothing runs.
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# pkg_credentials_owners <tool>: print the file of every owner that has files for the tool.
pkg_credentials_owners() {
    local file
    while IFS= read -r file; do
        [[ -n "$file" ]] || continue
        # Not a pipe into grep -q: it ends at the match, and an owner that still prints would fail
        # under pipefail and be left out.
        # shellcheck disable=SC1090
        if (source "$file" && declare -F pkg_credentials_tools >/dev/null && tools="$(pkg_credentials_tools)" && grep -Fxq -- "$1" <<<"$tools"); then
            printf '%s\n' "$file"
        fi
    done < <(extension_files pkg.credentials)
    return 0
}

# pkg_credentials_run <check|write> <tool>: call the function of every owner of the tool. The
# result is 0 when every one succeeded, else the first code that was not 0.
pkg_credentials_run() {
    local verb="$1" tool="$2" file rc=0 one
    while IFS= read -r file; do
        [[ -n "$file" ]] || continue
        one=0
        # shellcheck disable=SC1090
        (source "$file" && "pkg_credentials_$verb" "$tool") || one=$?
        [[ "$rc" -eq 0 ]] && rc="$one"
    done < <(pkg_credentials_owners "$tool")
    return "$rc"
}

# pkg_credentials_any <tool>: succeeds when a module has files for the tool.
pkg_credentials_any() {
    [[ -n "$(pkg_credentials_owners "$1")" ]]
}
