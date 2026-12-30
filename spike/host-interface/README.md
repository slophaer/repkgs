# Spike: `finish` against a host interface

`finish.star` and what it loads are a port of the ELF part of `builder/finish.nu`, `debug.nu`, `launchers.nu` and
`exports.nu`. A module gets the host as the argument `h` (`host.star`) and uses nothing else.

    nix-build spike/host-interface -A jq.star            # finish.star on the tree that jq installs
    nix-build spike/host-interface -A jq.luau            # the same with luau/finish.luau
    nix-build spike/host-interface -A luau-check         # luau-analyze on all modules
    nix-build spike/host-interface -A jq.nu              # builder/finish.nu on the same tree
    nix-build spike/host-interface -A jq.changed.odd.star  # with a change from default.nix

The outputs are content-addressed: when both do the same, they have one store path.

## Results, 2026-12-29, x86_64-linux

- `out` and `debug` have the same path with nu and rig: jq, zlib, xz, ncurses, zstd, openssl, bc, fd.
- For all but ncurses and fd that is also the path of the package itself. Those two do not build the same twice.
- The change `odd` (scripts, links, a manual page, a mode 0111 file) gives one path. Ten faults stop both, each for the same reason.
- Median of 5, in ms, nu / rig: fd 957 / 567, jq 404 / 179, ncurses 4575 / 1691, openssl 9237 / 2799. Other builds ran beside it.

## What the draft of the interface lacked

- `real_path`, a `depth` for `walk`, and a choice in `stat` to follow a link.
- rig has no functions for paths as text (`paths.star`), no "find all" for patterns, and no `{a,b}` in `glob`.

## Not done

- Mach-O, COFF, `prebuilt = true`, `tests.separate`, the summary of jig's log.
- `spec` has no types yet: a wrong name in `b.spec.get("…")` is not found.
- Nothing stops a module that calls rig's own `read` or `sh`. The modules here do not.
- rig's spec test fails, because README.md of rig does not describe the new functions.

## Luau

`luau/` has the same port in Luau 0.751, with its own host in C++ (`pkgs/lu/luau-host/host.cpp`), built by our clang. `types.luau` is the interface.

- `out` and `debug` have the same path as with nu and rig for all 8 packages. `odd` too, and the ten faults stop it.
- Median of 5, in ms: fd 292, jq 50, ncurses 1075, openssl 1763. Most of the gain over rig is the host, which does file work itself.
- 12 planted mistakes: `luau-analyze` finds 10, `rig check` 1. Luau misses a wrong option name (the host refuses it at run
  time) and a comparison with a `kind` that does not exist.
- A module has no `io` or `os`: it can only do what `h` gives it.
- Lines without comments, finish, debug, exports and launchers: nu 420, rig 373, Luau 629. `host.cpp` has 765.
- No operator `|`: a pipe is `pipe(cmd(…), cmd(…))`. Tables have no order, so `json.object` and `json.keys` keep it.
- JSON that comes in is not checked against `types.luau`: it is `any` until main.luau gives it a type.

### Inline steps in package.nix

A phase can have `luau = ''…''` where it had `run = ''…''` (`nix/package.nix`). `step.luau` runs it. The functions it can use
are in `types.luau`, `Step`, each by its bare name. What it puts in `env` holds for later phases too.

    nix-build . -A ncurses -A fontconfig-headers -A go -A tre
    nix-build spike/host-interface -A luau-steps       # luau-analyze on the steps of all packages, builds none of them

- Five steps in four packages. All four packages have the store path of the Nushell version. ncurses only when both build with
  a cold or both with a warm `config.cache` (the bug above). The hashes of other packages did not change.
- 12 planted mistakes: `luau-analyze` finds 10. The check of `lints/package-scripts.nu` finds 4 of the 11 that Nushell can have.
- `replace`, `match`, `remove`, `tool` and `env.X` fail when there is nothing to replace, find, remove or read.
- Not built: the branches for cross and Windows in go and ncurses. They are only type-checked.
- `pcall` still hides a failed command.
