#!/usr/bin/env bash
# Reusable helpers for resolving 1Password (op://) secrets from a
# non-interactive / coding-agent shell via the desktop biometric-unlock
# popup. SOURCE this file from a recipe or script; do not execute it
# directly (it only defines functions).
#
# See ../SKILL.md for the rationale and gotchas behind each function.
#
# DESIGN CONSTRAINTS (deliberate, don't "clean up" without reading these):
#   * No `set -e/-u/pipefail` here — a sourced file must NOT mutate the
#     caller's shell options.
#   * No `${1:?...}` argument assertions — in a non-interactive shell that
#     EXITS the caller's script instead of returning an error. Every
#     function validates explicitly and returns non-zero.
#   * Timeouts are resolved portably: stock macOS has NO `timeout` binary
#     (it is GNU coreutils), which is exactly the platform this skill
#     targets. See _op_timeout below.
#   * PORTABILITY (verified, keep it this way): runs under macOS stock bash
#     3.2 as well as bash 5.x and zsh — so no bash-4+ features (no
#     associative arrays, no `mapfile`, no `${var,,}`, no `local -n`).
#     `jq` is OPTIONAL — only the JSON-introspection helpers need it, and it
#     ships in /usr/bin only on macOS 15+. Everything else uses `op` alone.
#   * Secrets are written to stdout ONLY. Never log them, never pass them
#     in argv, and beware `set -x` in the caller (it echoes captured
#     values). Prefer op_run_biometric / op_read_to_file so the value
#     never transits a shell variable at all.
#
# Config:
#   OP_ACCOUNT_FULL  full account sign-in address (e.g. team.example.1password.com).
#                    NEVER a bare shorthand — a machine signed into more than
#                    one account errors with "found more than one account
#                    matching". Falls back to OP_ACCOUNT if that is set.
#
# Usage:
#   source op-helpers.sh
#   export OP_ACCOUNT_FULL="team.example.1password.com"
#   op_doctor || exit 1
#   TOKEN="$(op_read_with_retry 'op://Vault/Item/field')"

if ! command -v op >/dev/null 2>&1 && command -v op.exe >/dev/null 2>&1; then
  # Works in bash and zsh: keeps op.exe's exit code (no PIPESTATUS), strips the
  # carriage returns, passes stdin through, and forwards the OP_* variables that
  # are set through WSLENV, since op.exe sees only the names WSLENV lists.
  op() {
    local _op_v _op_val _op_wslenv="${WSLENV:-}" _op_out _op_rc
    for _op_v in OP_ACCOUNT OP_BIOMETRIC_UNLOCK_ENABLED OP_SERVICE_ACCOUNT_TOKEN \
                 OP_CONNECT_HOST OP_CONNECT_TOKEN OP_CACHE OP_DEBUG OP_FORMAT; do
      eval "_op_val=\${${_op_v}+set}"
      [[ "${_op_val}" == set ]] || continue
      case ":${_op_wslenv}:" in
        *":${_op_v}:"* | *":${_op_v}/"*) ;;
        *) _op_wslenv="${_op_wslenv:+${_op_wslenv%:}:}${_op_v}" ;;
      esac
    done
    # The trailing x keeps the output's own last newline.
    _op_out="$(WSLENV="${_op_wslenv}" op.exe "$@"; _op_rc=$?; printf x; exit "${_op_rc}")"
    _op_rc=$?
    _op_out="${_op_out%x}"
    printf '%s' "${_op_out//$'\r'/}"
    return "${_op_rc}"
  }
fi

# ---------------------------------------------------------------------------
# internal: _op_ref_of <op://ref | file> prints one reference without "op://":
# the argument itself, or the first reference in a file outside a # comment
# (a # at the start of a line, or after a space, starts one).
# A reference may contain spaces (op://Shared Infra/CI Token/token); it ends
# at a quote or at the end of the line, and a {{ }} template keeps its tail,
# which the callers drop with the field.
# ---------------------------------------------------------------------------
_op_ref_of() {
  local input="${1:-}" ref=""
  if [[ "${input}" == op://* ]]; then
    ref="${input}"
  elif [[ -f "${input}" ]]; then
    ref="$(sed -E 's/(^|[[:space:]])#.*$//' "${input}" 2>/dev/null | grep -o 'op://[^"'\'']*' | head -n 1 || true)"
  fi
  [[ -n "${ref}" ]] || return 1
  printf '%s' "${ref#op://}"
}

# ---------------------------------------------------------------------------
# op_extract_vault <op://ref | file_path | vault_name>
#
# Prints the vault of an op://<Vault>/<Item>/<field> reference, or of the first
# reference in a file, or the argument itself when it is neither.
# ---------------------------------------------------------------------------
op_extract_vault() {
  local input="${1:-}" ref
  [[ -n "${input}" ]] || return 1
  if ref="$(_op_ref_of "${input}")"; then
    printf '%s' "${ref%%/*}"
    return 0
  fi
  [[ -f "${input}" ]] && return 1
  printf '%s' "${input}"
}

# ---------------------------------------------------------------------------
# op_list_account_urls
#
# Prints the URL column (first column) of each configured 1Password account.
# Retries once for the desktop app sync settle race.
# ---------------------------------------------------------------------------
op_list_account_urls() {
  local out=""
  out="$(op account list 2>/dev/null | tr -d '\r' || true)"
  if [[ -z "${out}" ]]; then
    out="$(op account list 2>/dev/null | tr -d '\r' || true)"
  fi
  printf '%s\n' "${out}" | awk 'NR>1 && NF>0 {print $1}'
}

# ---------------------------------------------------------------------------
# op_extract_item <op://ref | file>
#
# Prints the item of an op://<Vault>/<Item>/<field> reference, or of the first
# reference in a file. Fails for a bare vault name.
# ---------------------------------------------------------------------------
op_extract_item() {
  local ref
  ref="$(_op_ref_of "${1:-}")" || return 1
  [[ "${ref}" == */* ]] || return 1
  ref="${ref#*/}"
  [[ -n "${ref%%/*}" ]] || return 1
  printf '%s' "${ref%%/*}"
}

# internal: _op_vault_state <account> <vault> prints "yes", "no", or "error"
# when the lookup itself failed (a prompt declined or timed out, the app
# locked). An empty list is an error too: every account has a vault, and op can
# answer empty at exit 0 right after an unlock. stdin is /dev/null: under WSL op.exe reads its stdin, and inside a
# loop over accounts it would swallow the rest of the list (op.exe 2.42.0).
_op_vault_state() {
  local account="$1" vault="$2" out
  if command -v jq >/dev/null 2>&1; then
    out="$(OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout 30 op vault list --account "${account}" --format=json 2>/dev/null </dev/null)" \
      || { echo error; return 0; }
    printf '%s' "${out}" | jq -e 'type == "array" and length > 0' >/dev/null 2>&1 || { echo error; return 0; }
    if printf '%s' "${out}" | jq -e --arg v "${vault}" 'any(.[]; .name == $v or .id == $v)' >/dev/null 2>&1; then
      echo yes
    else
      echo no
    fi
  else
    out="$(OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout 30 op vault list --account "${account}" 2>/dev/null </dev/null)" \
      || { echo error; return 0; }
    # The NAME column starts where its header does, so a name keeps its spaces.
    printf '%s\n' "${out}" | tr -d '\r' | V="${vault}" awk '
        NR == 1 { col = index($0, "NAME"); next }
        NF > 0 && col > 0 {
          rows++; name = substr($0, col); sub(/[ ]+$/, "", name)
          if ($1 == ENVIRON["V"] || name == ENVIRON["V"]) found = 1
        }
        END { if (!rows) print "error"; else if (found) print "yes"; else print "no" }'
    return 0
  fi
}

# internal: _op_item_state <account> <vault> <item> prints "yes", "no", or
# "error". Only the exit code and the error text of `op item get` are read;
# its output, which holds the item's values, goes to /dev/null. "no" needs
# op's own "isn't an item" message; anything else, such as a title that
# matches several items, is "error", never "no".
_op_item_state() {
  local account="$1" vault="$2" item="$3" err
  if err="$(OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout 30 \
      op item get "${item}" --vault "${vault}" --account "${account}" --format=json 2>&1 >/dev/null </dev/null)"; then
    echo yes
  elif [[ "${err}" == *"isn't an item"* ]]; then
    echo no
  else
    echo error
  fi
}

# internal: the routing cache, 0600, one line per answer:
#   <vault> TAB <item> TAB <account> TAB <signed-in accounts, comma-separated>
# An empty item means the vault exists in that account only. An answer is used
# only while the same accounts are signed in, so signing in to another account
# (which may have a vault of the same name) asks again. It holds names, never a
# secret. The older op-vault-map.tsv is not read: it kept the first account that
# had a vault, which was wrong for a vault such as Private that every account has.
_op_route_cache() {
  printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}/rigz/op-account-map.tsv"
}

_op_route_cache_get() { # vault item signed-in-accounts(comma)
  local cache
  cache="$(_op_route_cache)"
  [[ -f "${cache}" ]] || return 1
  V="$1" I="$2" A="$3" awk -F'\t' '
    $1 == ENVIRON["V"] && $2 == ENVIRON["I"] && $4 == ENVIRON["A"] { print $3; found = 1; exit }
    END { exit !found }' "${cache}" 2>/dev/null
}

_op_route_cache_put() { # vault item account signed-in-accounts(comma)
  local cache
  # A tab or a newline in a name would break the file: such names are not cached.
  case "$1$2$3$4" in *$'\t'* | *$'\n'*) return 0 ;; esac
  cache="$(_op_route_cache)"
  ( umask 077
    mkdir -p "$(dirname "${cache}")" &&
      { V="$1" I="$2" awk -F'\t' '!($1 == ENVIRON["V"] && $2 == ENVIRON["I"])' "${cache}" 2>/dev/null
        printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; } > "${cache}.$$" &&
      mv -f "${cache}.$$" "${cache}" ) 2>/dev/null || true
}

# internal: _op_join <newline-separated list> prints it as "a, b".
_op_join() {
  printf '%s\n' "$1" | grep . | paste -sd, - | sed 's/,/, /g'
}

# ---------------------------------------------------------------------------
# op_resolve_account_for_vault [op://ref | file | vault]
#
# Prints the 1Password account to pass to --account, without OP_ACCOUNT:
#   1. OP_ACCOUNT_FULL or OP_ACCOUNT, when set.
#   2. The only account, when one is signed in.
#   3. With several, the one account that has the reference's vault.
#   4. When several accounts have that vault (built-in vaults such as Private
#      exist in every account), the one account whose vault holds the
#      reference's item.
# It never guesses: a vault or an item in several accounts, in none, or a
# lookup that failed (a prompt declined or timed out) returns 2 with the reason,
# and nothing is cached. Answers are cached in ~/.config/rigz/op-account-map.tsv
# (0600, names only) while the same accounts stay signed in. Each lookup can
# raise an approval prompt; it says so on stderr first.
# ---------------------------------------------------------------------------
op_resolve_account_for_vault() {
  local hint="${1:-}"
  local explicit="${OP_ACCOUNT_FULL:-${OP_ACCOUNT:-}}"
  if [[ -n "${explicit}" ]]; then
    printf '%s' "${explicit}"
    return 0
  fi

  local accts_raw acct_count=0 first_acct="" line signed
  accts_raw="$(op_list_account_urls)"
  while IFS= read -r line; do
    [[ -z "${line}" ]] && continue
    acct_count=$((acct_count + 1))
    [[ -z "${first_acct}" ]] && first_acct="${line}"
  done <<< "${accts_raw}"

  if [[ "${acct_count}" -eq 0 ]]; then
    echo "op-helpers: no 1Password accounts linked to CLI (enable CLI integration in 1Password Desktop)" >&2
    return 2
  fi
  if [[ "${acct_count}" -eq 1 ]]; then
    printf '%s' "${first_acct}"
    return 0
  fi
  signed="$(printf '%s\n' "${accts_raw}" | grep . | LC_ALL=C sort | paste -sd, -)"

  local vault="" item="" cached
  if [[ -n "${hint}" ]]; then
    vault="$(op_extract_vault "${hint}" || true)"
    item="$(op_extract_item "${hint}" || true)"
  fi
  if [[ -z "${vault}" ]]; then
    echo "op-helpers: ${acct_count} 1Password accounts configured; pass -a <account> or an op://<Vault>/... reference for auto-routing" >&2
    return 2
  fi

  if cached="$(_op_route_cache_get "${vault}" "" "${signed}")" \
     || { [[ -n "${item}" ]] && cached="$(_op_route_cache_get "${vault}" "${item}" "${signed}")"; }; then
    printf '%s' "${cached}"
    return 0
  fi

  echo "op-helpers: looking for vault '${vault}' in ${acct_count} accounts; each may raise a 1Password approval prompt" >&2
  # Account lists are newline-separated; _op_join formats one for a message.
  # ${nl} and not $'\n' inside ${var:+...}: zsh does not expand $'...' there.
  local with_vault="" failed="" state n nl=$'\n'
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    state="$(_op_vault_state "${line}" "${vault}")"
    case "${state}" in
      yes) with_vault="${with_vault:+${with_vault}${nl}}${line}" ;;
      error) failed="${failed:+${failed}${nl}}${line}" ;;
    esac
  done <<< "${accts_raw}"
  if [[ -n "${failed}" ]]; then
    echo "op-helpers: could not list the vaults of $(_op_join "${failed}") (a prompt not approved, or the app locked); run again, or pass -a <account>" >&2
    return 2
  fi
  if [[ -z "${with_vault}" ]]; then
    echo "op-helpers: no signed-in account has a vault '${vault}'; pass -a <account>" >&2
    return 2
  fi
  n="$(printf '%s\n' "${with_vault}" | grep -c . || true)"
  if [[ "${n}" -eq 1 ]]; then
    _op_route_cache_put "${vault}" "" "${with_vault}" "${signed}"
    printf '%s' "${with_vault}"
    return 0
  fi
  if [[ -z "${item}" ]]; then
    echo "op-helpers: vault '${vault}' exists in ${n} accounts ($(_op_join "${with_vault}")); pass an op://${vault}/<item>/<field> reference, or -a <account>" >&2
    return 2
  fi

  echo "op-helpers: vault '${vault}' exists in ${n} accounts; looking for item '${item}' in each" >&2
  local with_item="" acct
  while IFS= read -r acct; do
    [[ -n "${acct}" ]] || continue
    state="$(_op_item_state "${acct}" "${vault}" "${item}")"
    case "${state}" in
      yes) with_item="${with_item:+${with_item}${nl}}${acct}" ;;
      error) failed="${failed:+${failed}${nl}}${acct}" ;;
    esac
  done <<< "${with_vault}"
  if [[ -n "${failed}" ]]; then
    echo "op-helpers: could not look for item '${item}' in $(_op_join "${failed}") (a prompt not approved, the app locked, or a title that matches several items); pass -a <account>" >&2
    return 2
  fi
  if [[ -z "${with_item}" ]]; then
    echo "op-helpers: no account has item '${item}' in vault '${vault}'; pass -a <account>" >&2
    return 2
  fi
  n="$(printf '%s\n' "${with_item}" | grep -c . || true)"
  if [[ "${n}" -gt 1 ]]; then
    echo "op-helpers: item '${item}' exists in vault '${vault}' of ${n} accounts ($(_op_join "${with_item}")); pass -a <account> or set OP_ACCOUNT to choose" >&2
    return 2
  fi
  _op_route_cache_put "${vault}" "${item}" "${with_item}" "${signed}"
  printf '%s' "${with_item}"
}

# ---------------------------------------------------------------------------
# internal: resolve the configured or vault-routed account.
# ---------------------------------------------------------------------------
_op_account() {
  op_resolve_account_for_vault "${1:-}"
}

# ---------------------------------------------------------------------------
# internal: portable timeout wrapper.
#   _op_timeout <seconds> <cmd> [args...]
# Resolution order: GNU timeout -> gtimeout (brew coreutils) -> perl alarm
# (perl ships with macOS) -> no timeout at all (warn once; `op` still has
# its own biometric authorization timeout, so this degrades but doesn't hang
# forever).
# ---------------------------------------------------------------------------
_OP_TIMEOUT_WARNED=0
_op_timeout() {
  local secs="$1"; shift
  # timeout, gtimeout and perl exec a program: they cannot run the op() function
  # defined above for op.exe, so that runs without a cap.
  if typeset -f "${1:-}" >/dev/null 2>&1; then
    "$@"
    return
  fi
  if command -v timeout >/dev/null 2>&1; then
    timeout "${secs}" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout "${secs}" "$@"
  elif command -v perl >/dev/null 2>&1; then
    perl -e 'alarm shift; exec @ARGV' "${secs}" "$@"
  else
    if [[ "${_OP_TIMEOUT_WARNED}" -eq 0 ]]; then
      echo "op-helpers: no timeout/gtimeout/perl found — running without a wall-clock cap" >&2
      _OP_TIMEOUT_WARNED=1
    fi
    "$@"
  fi
}

# ---------------------------------------------------------------------------
# op_doctor
#
# Prerequisite check that touches NO secrets. Run this before blaming a
# failing read on a wrong reference — most failures are environmental.
# Returns non-zero if a hard prerequisite is missing.
# ---------------------------------------------------------------------------
op_doctor() {
  local account rc=0
  if ! command -v op >/dev/null 2>&1; then
    echo "op_doctor: FAIL  'op' CLI not installed or not on PATH" >&2
    echo "op_doctor:       PATH gap is common when an agent/GUI process inherits a minimal PATH." >&2
    echo "op_doctor:       Homebrew installs it at /opt/homebrew/bin/op (Apple Silicon), /usr/local/bin/op (Intel)" >&2
    echo "op_doctor:       or /home/linuxbrew/.linuxbrew/bin/op (Linux). On WSL2, op.exe of Windows also works." >&2
    return 1
  fi
  echo "op_doctor: ok    op $(op --version 2>/dev/null) (desktop-app integration needs 2.x)"

  # jq is OPTIONAL: only the JSON-introspection helpers need it. It ships in
  # /usr/bin only on macOS 15+ — older macOS needs `brew install jq`.
  if command -v jq >/dev/null 2>&1; then
    echo "op_doctor: ok    jq present (JSON helpers available)"
  else
    echo "op_doctor: note  jq absent — op_item_category / op_read_by_title_json unavailable;"
    echo "op_doctor:       use op_read_field (jq-free) or 'brew install jq'."
  fi

  if ! account="$(_op_account)"; then
    rc=1
  else
    echo "op_doctor: ok    account = ${account}"
    if ! OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout 30 \
        op whoami --account "${account}" >/dev/null 2>&1; then
      echo "op_doctor: WARN  'op whoami' did not succeed — the desktop app may be closed," >&2
      echo "op_doctor:       its CLI/biometric integration off, or the popup was not approved." >&2
      rc=1
    else
      echo "op_doctor: ok    authenticated session reachable"
    fi
  fi
  return "${rc}"
}

# ---------------------------------------------------------------------------
# op_read_biometric <op://ref> [timeout_seconds]
#
# Resolve one secret via the desktop biometric popup, printing it to stdout.
# Returns non-zero on empty/failed resolution. NOTE an empty result at exit
# code 0 from `op` is a real case (wrong field name for the item's category,
# or the first-read-after-unlock race) — that is why emptiness is treated as
# failure here rather than passed through.
# ---------------------------------------------------------------------------
op_read_biometric() {
  local ref="${1:-}" timeout_s="${2:-120}" account value
  if [[ -z "${ref}" ]]; then
    echo "usage: op_read_biometric <op://ref> [timeout_seconds]" >&2
    return 2
  fi
  account="$(_op_account "${ref}")" || return 2

  value="$(
    OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
      op read --no-newline "${ref}" --account "${account}" 2>/dev/null | tr -d '\r'
  )"
  if [[ -z "${value}" ]]; then
    echo "op_read_biometric: empty/failed resolution for ${ref}" >&2
    echo "op_read_biometric: check, in order: op_doctor; the item's category->field" >&2
    echo "op_read_biometric: convention (LOGIN=password, API_CREDENTIAL=credential);" >&2
    echo "op_read_biometric: the vault/item spelling. See ../SKILL.md diagnostics." >&2
    return 1
  fi
  printf '%s' "${value}"
}

# ---------------------------------------------------------------------------
# op_warm_session [timeout_seconds]
#
# Settle a fresh biometric unlock before a batch of reads. Mitigates the
# "first read right after approval returns empty at exit 0" race. Also
# re-arms a session that decayed mid-run. Best-effort; always returns 0.
# ---------------------------------------------------------------------------
op_warm_session() {
  local timeout_s="${1:-60}" hint="${2:-}" account
  if account="$(_op_account "${hint}" 2>/dev/null)"; then
    OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
      op whoami --account "${account}" >/dev/null 2>&1 || true
    return 0
  fi
  local line
  while IFS= read -r line; do
    [[ -z "${line}" ]] && continue
    OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
      op whoami --account "${line}" >/dev/null 2>&1 || true
  done < <(op_list_account_urls)
  return 0
}

# ---------------------------------------------------------------------------
# op_read_with_retry <op://ref> [timeout_seconds] [retries]
#
# Warm-up + retry-on-empty, for the FIRST secret of a batch. Keep `retries`
# small (default 1): every retry can mean another popup for the operator,
# and blind retry loops turn one prompt into prompt spam.
# ---------------------------------------------------------------------------
op_read_with_retry() {
  local ref="${1:-}" timeout_s="${2:-120}" retries="${3:-1}" value attempt=0
  if [[ -z "${ref}" ]]; then
    echo "usage: op_read_with_retry <op://ref> [timeout_seconds] [retries]" >&2
    return 2
  fi
  op_warm_session 60 "${ref}"
  while (( attempt <= retries )); do
    if value="$(op_read_biometric "${ref}" "${timeout_s}")"; then
      printf '%s' "${value}"
      return 0
    fi
    attempt=$(( attempt + 1 ))
  done
  return 1
}

# ---------------------------------------------------------------------------
# op_preflight_len <op://ref> [timeout_seconds]
#
# Reachability check that NEVER prints the resolved value — only its byte
# length (0 = unreachable/empty). This is the ONLY safe way to verify a
# reference from an agent shell, because anything printed to stdout lands
# in the conversation transcript permanently.
# ---------------------------------------------------------------------------
op_preflight_len() {
  local ref="${1:-}" timeout_s="${2:-120}" value
  if [[ -z "${ref}" ]]; then
    echo "usage: op_preflight_len <op://ref> [timeout_seconds]" >&2
    return 2
  fi
  if ! value="$(op_read_biometric "${ref}" "${timeout_s}")"; then
    echo 0
    return 1
  fi
  printf '%s' "${value}" | wc -c | tr -d ' '
}

# ---------------------------------------------------------------------------
# op_read_to_file <op://ref> <out_path> [timeout_seconds]
#
# Land a secret directly in a file via `op read --out-file`, which creates it
# 0600 by default (--file-mode) — safer than shell redirection, which uses
# the ambient umask. The value never transits a shell variable, an argv
# entry, or the transcript.
# ---------------------------------------------------------------------------
op_read_to_file() {
  local ref="${1:-}" out="${2:-}" timeout_s="${3:-120}" account
  if [[ -z "${ref}" || -z "${out}" ]]; then
    echo "usage: op_read_to_file <op://ref> <out_path> [timeout_seconds]" >&2
    return 2
  fi
  account="$(_op_account "${ref}")" || return 2

  OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
    op read --no-newline --out-file "${out}" --file-mode 0600 --force \
      "${ref}" --account "${account}" >/dev/null 2>&1 \
    || { echo "op_read_to_file: failed to write ${out} from ${ref}" >&2; return 1; }

  if [[ ! -s "${out}" ]]; then
    echo "op_read_to_file: wrote an EMPTY file for ${ref} — check the field name" >&2
    return 1
  fi
}

# ---------------------------------------------------------------------------
# op_run_biometric <env-file> <cmd> [args...]
#
# Preferred shape when a subprocess needs the secret: `op run` injects
# op:// references from an env file as real environment variables for the
# duration of the subprocess only. The secret never touches disk, argv,
# shell history, or the agent transcript.
#
# The env file holds REFERENCES, not secrets, and is safe to commit:
#   GITHUB_TOKEN=op://Vault/Item/token
#   DB_PASSWORD=op://Vault/Database/password
# ---------------------------------------------------------------------------
op_run_biometric() {
  local env_file="${1:-}"; shift 2>/dev/null || true
  local account
  if [[ -z "${env_file}" || $# -eq 0 ]]; then
    echo "usage: op_run_biometric <env-file> <cmd> [args...]" >&2
    return 2
  fi
  if [[ ! -f "${env_file}" ]]; then
    echo "op_run_biometric: env file not found: ${env_file}" >&2
    return 2
  fi
  account="$(_op_account "${env_file}")" || return 2

  OP_BIOMETRIC_UNLOCK_ENABLED=true \
    op run --env-file="${env_file}" --account "${account}" -- "$@"
}

# ---------------------------------------------------------------------------
# op_inject_biometric <tpl_file> <out_file> [timeout_seconds]
#
# Renders an op:// template file into <out_file> with 0600 permissions,
# automatically resolving the 1Password account from the template's vault.
# ---------------------------------------------------------------------------
op_inject_biometric() {
  local tpl_file="${1:-}" out_file="${2:-}" timeout_s="${3:-120}" account
  if [[ -z "${tpl_file}" || -z "${out_file}" ]]; then
    echo "usage: op_inject_biometric <tpl_file> <out_file> [timeout_seconds]" >&2
    return 2
  fi
  if [[ ! -f "${tpl_file}" ]]; then
    echo "op_inject_biometric: template file not found: ${tpl_file}" >&2
    return 2
  fi
  account="$(_op_account "${tpl_file}")" || return 2

  OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
    op inject -f -i "${tpl_file}" -o "${out_file}" --account "${account}" >/dev/null \
    || { echo "op_inject_biometric: failed to render ${tpl_file} -> ${out_file}" >&2; return 1; }
  chmod 600 "${out_file}"
}

# ---------------------------------------------------------------------------
# internal: require jq, with an actionable message naming the jq-free path.
# ---------------------------------------------------------------------------
_op_need_jq() {
  command -v jq >/dev/null 2>&1 && return 0
  echo "op-helpers: this helper needs 'jq', which ships in /usr/bin only on macOS 15+." >&2
  echo "op-helpers: install it (brew install jq) or use op_read_field, which is jq-free." >&2
  return 3
}

# ---------------------------------------------------------------------------
# op_read_field <title> <vault> <field_label> [timeout_seconds]
#
# jq-FREE value retrieval via `op item get --fields`. Prefer this on machines
# where jq may be absent.
#
# `--reveal` is REQUIRED: without it `op` conceals sensitive field values.
# CAVEAT: this output path CSV-quote-wraps values containing commas (a display
# artifact — the stored value is clean). If the secret may contain a comma,
# use op_read_biometric with an op:// reference instead.
# ---------------------------------------------------------------------------
op_read_field() {
  local title="${1:-}" vault="${2:-}" label="${3:-}" timeout_s="${4:-120}" account value
  if [[ -z "${title}" || -z "${vault}" || -z "${label}" ]]; then
    echo "usage: op_read_field <title> <vault> <field_label> [timeout_seconds]" >&2
    return 2
  fi
  account="$(_op_account "${vault}")" || return 2

  value="$(
    OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
      op item get "${title}" --vault "${vault}" --account "${account}" \
      --fields "label=${label}" --reveal 2>/dev/null
  )"
  if [[ -z "${value}" ]]; then
    echo "op_read_field: empty/failed resolution for '${title}' field '${label}'" >&2
    return 1
  fi
  printf '%s' "${value}"
}

# ---------------------------------------------------------------------------
# op_item_category <title> <vault> [timeout_seconds]
#
# Print an item's category. Run this BEFORE writing an op:// reference — the
# field name that holds the secret depends on it, and a wrong field name
# returns EMPTY silently rather than erroring. Requires jq.
# ---------------------------------------------------------------------------
op_item_category() {
  local title="${1:-}" vault="${2:-}" timeout_s="${3:-120}" account
  if [[ -z "${title}" || -z "${vault}" ]]; then
    echo "usage: op_item_category <title> <vault> [timeout_seconds]" >&2
    return 2
  fi
  _op_need_jq || return 3
  account="$(_op_account "${vault}")" || return 2

  OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
    op item get "${title}" --vault "${vault}" --account "${account}" \
    --format=json 2>/dev/null | jq -r '.category'
}

# ---------------------------------------------------------------------------
# op_field_for_category <category>
#
# Conventional field holding the secret value, by item category. A wrong
# field name returns EMPTY silently from `op read` — the single most common
# cause of "the recipe ran clean but the secret is blank".
# ---------------------------------------------------------------------------
op_field_for_category() {
  case "${1:-}" in
    LOGIN) echo "password" ;;
    API_CREDENTIAL) echo "credential" ;;
    SECURE_NOTE) echo "<no default — list labels: op item get <title> --format=json | jq -r '.fields[].label'>" ;;
    *) echo "<unknown category — check: op item get <title> --format=json | jq -r .category>" ;;
  esac
}

# ---------------------------------------------------------------------------
# op_read_by_title_json <title> <vault> <field_label> [timeout_seconds]
#
# Fallback for item titles containing characters `op read 'op://...'`
# rejects with "invalid character in secret reference" (colons, em-dashes,
# and generally anything outside [A-Za-z0-9 _.-]). Resolves by item lookup +
# field-label match instead of a literal op:// path.
# ---------------------------------------------------------------------------
op_read_by_title_json() {
  local title="${1:-}" vault="${2:-}" label="${3:-}" timeout_s="${4:-120}" account value
  if [[ -z "${title}" || -z "${vault}" || -z "${label}" ]]; then
    echo "usage: op_read_by_title_json <title> <vault> <field_label> [timeout_seconds]" >&2
    return 2
  fi
  _op_need_jq || return 3
  account="$(_op_account "${vault}")" || return 2

  value="$(
    OP_BIOMETRIC_UNLOCK_ENABLED=true _op_timeout "${timeout_s}" \
      op item get "${title}" --vault "${vault}" --account "${account}" \
      --format=json 2>/dev/null \
      | jq -r --arg label "${label}" '.fields[] | select(.label==$label) | .value'
  )"
  if [[ -z "${value}" || "${value}" == "null" ]]; then
    echo "op_read_by_title_json: empty/failed resolution for '${title}' field '${label}'" >&2
    return 1
  fi
  printf '%s' "${value}"
}
