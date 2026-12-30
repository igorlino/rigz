# The fixture of the README banner

Three small modules for the terminal in the banner at the top of the README.
Each has the id and the messages of a real module of `rigz`, and hooks that do no work on a machine: a check looks for a mark in the home folder of the run, and an install writes that mark.

`scripts/banner-demo.sh` runs `rigz doctor` and `rigz doctor --fix` on them, in a temporary home folder, and prints what the binary printed.
`docs/assets/banner.txt` holds that output, and `tests/shell/test-banner.sh` fails when the two differ.
