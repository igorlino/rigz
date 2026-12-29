#!/usr/bin/env bash
# Fails when a file of this repository names a host, an address or a private
# name that must not be public. Three checks:
#
#   1. Every host in an http(s) URL is on scripts/allowed-hosts.txt.
#   2. Every e-mail address is on scripts/allowed-addresses.txt, by itself or by its domain.
#   3. No line matches a pattern of .private-names, when that file exists.
#
# .private-names is local and never committed: it holds the names themselves
# (one extended regular expression per line, case ignored, '#' for a comment).
# Check 3 prints the place of a match and not its text, so that a log never
# repeats the name. Runs on bash 3.2 with BSD or GNU tools.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

hosts_file=scripts/allowed-hosts.txt
addresses_file=scripts/allowed-addresses.txt
private_file=.private-names
failed=0

# Tracked files and new files that are not ignored; binary files are skipped.
search() {
    git grep --untracked -I "$@" || true
}

entries() {
    grep -vE '^[[:space:]]*(#|$)' "$1" || true
}

found="$(search -hoE 'https?://[A-Za-z0-9._-]+' | sed -E 's#^https?://##; s#\.+$##' | tr '[:upper:]' '[:lower:]' | sort -u)"
allowed="$(entries "$hosts_file")"
while IFS= read -r host; do
    [[ -n "$host" ]] || continue
    if ! grep -Fxq -- "$host" <<<"$allowed"; then
        failed=1
        echo "check-names: host not on $hosts_file: $host" >&2
        search -nF -- "://$host" | cut -d: -f1,2 | sed 's/^/  /' >&2
    fi
done <<<"$found"

found="$(search -hoE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' | tr '[:upper:]' '[:lower:]' | sort -u)"
allowed="$(entries "$addresses_file")"
while IFS= read -r address; do
    [[ -n "$address" ]] || continue
    # A line that starts with @ allows every address at that domain: the example domains.
    if ! grep -Fxq -- "$address" <<<"$allowed" && ! grep -Fxq -- "@${address#*@}" <<<"$allowed"; then
        failed=1
        echo "check-names: address not on $addresses_file, at:" >&2
        search -nFi -- "$address" | cut -d: -f1,2 | sed 's/^/  /' >&2
    fi
done <<<"$found"

if [[ -f "$private_file" ]]; then
    n=0
    while IFS= read -r pattern; do
        n=$((n + 1))
        hits="$(search -niE -e "$pattern" | cut -d: -f1,2)"
        if [[ -n "$hits" ]]; then
            failed=1
            echo "check-names: pattern $n of $private_file matches at:" >&2
            while IFS= read -r hit; do
                echo "  $hit" >&2
            done <<<"$hits"
        fi
    done <<<"$(entries "$private_file")"
else
    echo "check-names: no $private_file here, so only hosts and addresses were checked"
fi

if [[ "$failed" -ne 0 ]]; then
    echo "check-names: failed. Replace the name with a neutral one, or add a public host to the list." >&2
    exit 1
fi
echo "check-names: ok"
