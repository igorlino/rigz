# `rigz sec` — Security & Fleet Auditing

All `rigz sec` commands run in the caller's current directory (`[no-cd]`).

## `rigz sec audit`

Scopes (`-s <scope>`) and their equivalent flags:

| Scope | Flag | Checks |
| --- | --- | --- |
| `deps` (alias `actions`) | `-d` | npm/pnpm/yarn, govulncheck, pip-audit/uv, cargo audit, and zizmor on `.github/workflows` |
| `secrets` (alias `git`) | `-g` | gitleaks on staged changes and recent history (regex fallback without gitleaks) |
| `perms` (alias `workstation`) | `-w` | 0600/0700 on credential files and `~/.ssh`, SSH keys, plaintext tokens in shell config, VS Code trust |
| `tls` | `-t` | TLS verification bypasses in env/rc files, CA bundles, compromised-CA distrust |
| `macos` | `-m` | FileVault, Application Firewall, Gatekeeper, SIP |
| `all` | `-a` | Everything above (default) |

```bash
rigz sec audit                          # all scopes
rigz sec audit -s deps -j               # dependency audit as JSON (clean stdout for parsing)
rigz sec audit -s perms -f              # fix permissions with chmod 600/700
rigz sec audit -d -f                    # auto-remediate vulnerable dependencies
rigz sec audit -g -t                    # combine flags: secrets + TLS
rigz sec audit -i                       # install gitleaks, govulncheck, zizmor
```

Each failing check prints a `run:` hint, also present as `fix` in `-j` output.

## `rigz sec distrust`

```bash
rigz sec distrust -c                    # check eMudhra G3 distrust: keychain deny, /etc/ssl/cert.pem, Apple pip (no sudo)
rigz sec distrust                       # apply (sudo); re-run after macOS updates, which can reset /etc/ssl/cert.pem
RIGZ_SKIP_LIVE_TLS=1 rigz sec distrust -c # offline check without the live TLS probe
```

## `rigz sec fleet`

Scans child git repositories under `-r <dir>` (default: `$PWD`).

```bash
rigz sec fleet -r ~/projects            # stack, risk, and status summary per repo
rigz sec fleet -l node -m               # Node repos only, Markdown report
rigz sec fleet -p 'TODO|FIXME' -j       # git grep -E across tracked files, JSON output
rigz sec fleet -D github.com/myorg -R   # filter by remote, list org repos missing locally (gh CLI)
```
