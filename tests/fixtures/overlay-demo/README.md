# The fixture of the overlay demo

One small overlay with a command name of its own, `kit`, for the terminal that the README and the website show under "Your own tool on top".
Its two commands print one fixed line each and reach nothing.
It passes `rigz module check`, and the test holds it to that.

`scripts/banner-demo.sh -o` puts the overlay in use in a temporary home folder, lets `rigz` write the name as a shim of `justz` below that folder, and prints what `kit`, `kith status`, `kit status` and `kit --which git` print.
`docs/assets/overlay.txt` holds that output, and `tests/shell/test-banner.sh` fails when the two differ, on a machine that has `just` and `justz`.
