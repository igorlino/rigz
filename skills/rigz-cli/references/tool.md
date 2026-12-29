# `rigz tool` — Developer Tooling & Runtimes

## Git & SSH (`[no-cd]`: runs in the current repository)

```bash
rigz tool git                           # repo status, branches, stashes, recent commits (global check outside a repo)
rigz tool git -c                        # global user.name/email, defaultBranch, SSH keys, 1Password SSH agent
rigz tool git -g                        # configure 1Password SSH agent (~/.ssh/config) and op-ssh-sign commit signing
rigz tool git -a 2                     # rewrite last 2 commits to the identity of the commit before them (unsigned; force-push if pushed)
rigz tool git -s                        # convert HTTPS remotes to SSH (-r <name> for one remote)
rigz tool git -x clone <url>            # clone with isolated config (no global/system config, no credential helper)
rigz tool git -x add -A                 # stage changes with isolated config
printf '\n' | rigz tool git -x commit -m 'feat(scope)!: summary'
```

The isolated commit prompts for an identity. Piping `printf '\n'` accepts the default identity so the command runs non-interactively.

## Node.js (nvm), Go, curl

```bash
rigz tool node -c                       # verify nvm, Node LTS, npm, Corepack, ~/.npmrc permissions
rigz tool node -i -l -p                 # install nvm, latest Node LTS, and enable Corepack
rigz tool node -V 22                    # install a specific version and make it the default
rigz tool node -L                       # list installed Node versions
rigz tool go -c                         # verify Go, GOPATH/bin on PATH, govulncheck
rigz tool go -i                         # install Go and govulncheck via Homebrew
rigz tool curl -c                       # Homebrew curl, its CA bundle, and which curl runs first on PATH
rigz tool curl -i -p                    # install keg-only Homebrew curl and opt in to putting it first on PATH
```

## 1Password CLI (zero-`.env` workflow, vault-based account routing)

```bash
rigz tool op -c                         # check op CLI and list registered accounts
rigz tool op -s                         # test biometric/desktop unlock across accounts
rigz tool op -V 'op://Vault/Item/field' # agent-safe check: byte length and account, never the secret
rigz tool op -e -f .op.refs -- npm test # run a command with op:// secrets injected via op run
rigz tool op -i cfg.tpl -o cfg.yml      # render an op:// template to a 0600 file via op inject
rigz tool op -r 'op://Vault/Item/field' -o f # write one secret to a 0600 file, never to the terminal
```

`rigz tool op` sets `OP_BIOMETRIC_UNLOCK_ENABLED=true` and finds the account that owns the reference's vault, so no `OP_ACCOUNT` is needed; pass `-a` to choose one.
A built-in vault such as `Private` exists in every account: routing then picks the account that holds the item, and refuses when the item is in several accounts, in none, or when a lookup failed (a prompt not approved); pass `-a` then.
In an agent session, prefer `-V` to check a reference and `-e` to hand secrets to a command; `-r` without `-o` prints the secret, which then lands in the transcript.
Announce an approval prompt before the command that raises it.

For non-interactive secret handling in agent sessions, also load the `biometric-1password` skill (an external skill: `rigz ai skills -i -s biometric-1password`).

## macOS, Shell, Terminal, Editors

```bash
rigz tool macos -c                      # inspect Finder, key repeat, and .DS_Store defaults
rigz tool macos -a                      # apply developer-friendly defaults
rigz tool omz -c                        # verify Oh My Zsh, Powerlevel10k, plugins, ~/.zshrc
rigz tool omz -u                        # update Oh My Zsh, Powerlevel10k, and plugins
rigz tool eza -i -a                     # install eza and its ls/ll/lt aliases
rigz tool lazygit -i -a                 # install lazygit, add the lg alias, write its delta-pager config (never overwrites a user config)
rigz tool zoxide -i -a                  # install zoxide, add z/zi init and exclude ~/.ssh, ~/.gnupg, ~/.config/op
rigz tool rumdl -p links ../repo/.agents/skills  # broken-link check of another repo's skills, no config needed there
rigz tool rumdl -p style -n             # preview style fixes for this repo's Markdown, write nothing
rigz tool phone                        # preview which files of the phone folder (DCIM/Camera) are missing here; changes nothing
rigz tool phone -a                     # copy them over SFTP with rclone (login from 1Password; rerun after an interruption)
rigz tool phone -a -j                  # same for an agent: one JSON object on stdout (ok, exit, error, files, bytes, failed, log)
rigz tool phone -c -j                  # check phone, login, every file size and leftover .partial files, as JSON
rigz tool phone -m                     # preview a mirror; deleting needs -a --allow-delete (ask the user first)
rigz tool phone -l -j                  # phone profiles (~/.config/rigz/phones.json) and whether each phone answers
rigz tool devcontainer                  # check the devcontainer.json of this repository for rigz (user not root, the rigz Feature)
rigz tool devcontainer -c ~/projects/api  # the same for another repository; exit 4 when it has no devcontainer.json
rigz tool devcontainer -s               # print the lines of devcontainer.json that add the rigz Feature and a user
rigz tool devcontainer -i               # install the dev container CLI (devcontainer) via Homebrew
rigz tool tlrc                          # install tlrc (tldr) and download the pages cache
rigz tool tlrc -c                       # check tlrc and the pages cache
rigz tool sevenzip -i                   # install 7-Zip (7zz) via Homebrew
rigz tool sevenzip -x secret.7z -o out  # extract .7z/.zip; 7zz prompts for the password when encrypted
rigz tool ghostty -f 28                 # set Ghostty font-size (no flag applies all defaults; -c checks, -i installs)
rigz tool vscode -c                     # VS Code CLI, curated/uncurated extensions, settings
rigz tool vscode -e all -s              # install curated extensions (the list of the tool-vscode module) and apply settings
rigz tool vscode -x uncurated -u        # remove uncurated extensions and update the rest
rigz tool vscode -x left                # uninstall only the extensions that left the list, after a question (exit 3 without a terminal; never pass -y)
rigz tool vscode -V                     # check the extension list (an entry's optional skip_platforms, e.g. ["darwin-arm64"], makes -e and -c skip it on that platform)
rigz tool vscode -t humao.rest-client -r 'debug billing API'   # temporarily allow + install an uncurated extension (30d default, -d up to 90; ~/.config/rigz/vscode-extra.json)
rigz tool vscode -x humao.rest-client   # uninstall it and drop its grant; expired grants fail -c until removed (never auto-uninstalled)
rigz tool chrome -c                     # verify Google Chrome app, 1Password extension, and security policies
rigz tool chrome -l                     # list curated Chrome extensions (modules/tool-chrome/data/chrome-extensions.json) with live status
rigz tool chrome -i -e 1password        # ensure a Chrome extension is installed, or open the Web Store
rigz tool chrome -A -j                  # audit installed Chrome extensions (uncataloged, MV2, risky permissions) and policies in JSON
rigz tool chrome -L -j                  # the extensions that left the list and are still installed, with the chrome:// page that removes each (rigz removes none)
rigz tool chrome -H                     # harden Chrome defaults (disable built-in password/card manager for 1Password, Enhanced Safe Browsing)
rigz tool chrome -d http://localhost:3000 -p 9222 # launch isolated Chrome dev profile with localhost CDP debugging
```

`lg` (lazygit) is an interactive TUI and `z`/`zi` (zoxide) are zsh functions that exist only in interactive shells. Agents should not launch them; use `rigz tool git` or plain `git` and absolute paths instead.

Agents must never run `rigz tool vscode -t` and never pass `-y`: a temporary grant bypasses the curated-extension policy. Ask the user to run it (`! rigz tool vscode -t <id> -r '<why>'`). Expired grants are removed with `-x <id>` or `-x uncurated`, after the user agrees.
