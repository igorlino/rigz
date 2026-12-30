# Contributing

`rigz` is at an early stage and its design still moves.
Open an issue before a larger change, so that the work fits [docs/design.md](docs/design.md).

## Build

The build needs Go, [`just`](https://github.com/casey/just), [`justz`](https://github.com/igorlino/justz), `rumdl` and ShellCheck.
A bare `just` shows the recipes, and `just help <recipe>` what one does and needs.

```sh
just build        # writes ./rigz
./rigz --version
just ci           # everything CI runs
```

To work on a module, set `RIGZ_ROOT` to the checkout.
`rigz` then runs the files of the checkout and not the ones in the binary, and says so on each run.

```sh
export RIGZ_ROOT="$PWD"
./rigz module check modules/tool-git
```

`AGENTS.md` has the layout of the repository and its rules, for a person as for an agent.

## Before a pull request

1. Run `just ci`.
2. Change the page that owns the fact in the same commit when the behaviour changes: [docs/writing-docs.md](docs/writing-docs.md) says which page that is.
3. Use a [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) subject, for example `feat(module): load the manifest`.

## Names

This repository holds no company name, private host, account name or personal address.
`just names-check` enforces it.
Use `example.com` and `user@example.com` in examples.
