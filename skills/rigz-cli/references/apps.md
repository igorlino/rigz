# `rigz apps` — Desktop Applications & Brewfile

Manages the curated apps of the catalog and the Brewfile of the workstation. `rigz apps list -j` prints the catalog of this system: Homebrew Casks, pinned disk images and `mas` apps on macOS; winget packages and pinned `.deb` files on WSL2.

```bash
rigz apps list                          # curated apps with category, tier (core/optional), source, and install status
rigz apps list -t optional              # filter by tier: core | optional
rigz apps list -C dev                   # filter: dev | productivity | utility | communication | media
rigz apps check                         # verify core apps (reports optional apps that are not installed)
rigz apps check -a                      # strictly verify core and optional apps
rigz apps check -j                      # JSON: apps, retired apps, summary (stdout is JSON only; exit 1 if a required app is missing or a retired app is installed)
rigz apps list -j                       # same JSON shape without failing on missing apps
rigz apps check -k ghostty              # verify one app (keys come from rigz apps list)
rigz apps install                       # install missing core (recommended=true) apps
rigz apps install -a                    # install every missing core and optional app
rigz apps install -k peazip             # PeaZip DMG: clears quarantine, installs Finder Quick Actions in ~/Library/Services
rigz apps install -k peazip -f          # reinstall even if the .app exists (refused with exit 3 while it runs)
rigz apps install -C dev -n             # dry run: print install commands for all dev apps
rigz apps install -s mas                # Mac App Store apps only (in a terminal, after an App Store sign-in)
rigz apps uninstall -k mdhero -n       # dry run: preview removing one app (uninstall needs -k, -C, -s, or -r)
rigz apps uninstall -r -n               # dry run: preview removing retired apps; drop -d to remove and re-apply the replacement's default handlers
rigz apps validate                      # check the catalog and the Brewfile against each other
rigz apps bundle -g                     # regenerate the curated-apps block of the Brewfile from the catalog
rigz apps bundle -c                     # check whether everything in the Brewfile is installed
rigz apps bundle -i                     # install all formulas, Casks, and MAS apps from the Brewfile
rigz apps bundle -l                     # what left the Brewfile and is still installed: formulae that may go, those that stay and why, casks
rigz apps bundle -x                     # uninstall the formulae that left, after a question (exit 3 without a terminal; never pass -y unasked)
```

Catalog entries carry `key`, `source` (`cask`, `dmg`, `mas`), `package`, `bundle`, `category`, `recommended` (`true` for core apps, `false` for optional apps), and `description`. Optional fields: `default_handler` (bundle id and UTIs set with `duti` after install), `hooks` (per-app install/uninstall/check handlers in `modules/apps/lib/hooks.sh`), and `asset_suffix` (GitHub DMG asset name, `{arch}` expands to `aarch64`/`x86_64`). After editing the catalog, run `rigz apps bundle -g` and `rigz apps validate`.

Running apps: `rigz apps install -f` and `rigz apps uninstall` never replace or remove the files of a running app (any process whose program lies inside its `.app` bundle). They exit 3 when that is the only failure and name the app to quit; `-d` reports it without failing. `-q` quits the app first: a normal quit through AppleScript, then SIGTERM, then SIGKILL, so unsaved work in that app is lost. In a terminal, rigz asks first; agents get no prompt, so ask the user before adding `-q`. An app that hosts the shell (Ghostty, the VS Code terminal) is never quit from inside itself: run that command from another terminal app. `rigz update apps` leaves running catalog casks out of the cask upgrade, upgrades the rest, and names the apps to quit.

Mac App Store apps: without a terminal (agents, scripts), `rigz apps install` defers `mas` apps and exits `3` after installing the rest, because mas needs `sudo` and an App Store sign-in that no command can detect. Report the deferred apps to the user and tell them to run `rigz apps install -s mas` in a terminal; never retry them yourself. `rigz apps bundle -i` skips the `mas` lines the same way.

Retiring an app (a change of the `rigz` repository): move its entry from `modules/apps/data/apps.<system>.json` to `apps-retired.<system>.json` (`key`, `source`, `package`, `bundle`, `replaced_by`, `reason`), then run `rigz apps bundle -g` and `rigz apps validate`. `rigz apps install` and `rigz apps check` report a retired app that is still installed (`check` exits non-zero); nothing is removed until the user runs `rigz apps uninstall -r`. Agents should run `rigz apps uninstall -r -n` first and ask before the real run.
