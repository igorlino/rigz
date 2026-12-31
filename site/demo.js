// Written by scripts/banner-demo.sh -s from the binary, run on tests/fixtures/banner. Run `just banner`; do not edit by hand.
window.RIGZ_DEMOS = [
  {
    "cmd": "rigz doctor",
    "out": "  ✅  tool-git         git signs and connects through the 1Password agent\n  ✅  tool-node        nvm and Node.js LTS are there\n  ❌  tool-zoxide      failed: zoxide or its shell hook is missing\n        run:\n          rigz setup tool-zoxide\n\n3 modules checked: 1 failed, 2 ok.\nRepair what rigz can repair: rigz doctor --fix"
  },
  {
    "cmd": "rigz doctor --fix",
    "out": "  ✅  tool-git         git signs and connects through the 1Password agent\n  ✅  tool-node        nvm and Node.js LTS are there\n==> tool-zoxide (install)\n  ✅  tool-zoxide      zoxide and its shell hook are there\n\n3 modules checked: 3 ok."
  },
  {
    "cmd": "rigz module list",
    "out": "core             -                                  enabled\ntool-git         check install                      enabled\ntool-node        check install                      enabled\ntool-zoxide      check install                      enabled"
  }
]
;
