# Spike: `finish` against a host interface

`finish.star` and what it loads are a port of the ELF part of `builder/finish.nu`, `debug.nu`, `launchers.nu` and
`exports.nu`. A module gets the host as the argument `h` (`host.star`) and uses nothing else.

    nix-build spike/host-interface -A jq.star            # finish.star on the tree that jq installs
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
