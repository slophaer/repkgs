# A development shell made of this set's packages, for a flake that wants the tools without
# nixpkgs' mkShell. Neither nix-shell (direnv's `use nix`) nor `nix develop` builds it: both
# source `$stdenv/setup` and evaluate `shellHook`, `nix develop` after swapping the builder's
# arguments for its own get-env.sh. Two consequences shape the derivation below.
#
#   - The builder must be called `bash`. develop.cc refuses anything else: "'nix develop' only
#     works on derivations that use 'bash' as their builder". A nu builder, which every package
#     of this set uses, cannot be entered.
#   - The search paths come from `$stdenv/setup`, a few exports, not from attributes: an
#     attribute PATH would replace the caller's under nix-shell, and under --pure leave none.
#     setup puts the shell's packages, then `baseTools`, before the caller's entries, as
#     nixpkgs' stdenv does with its own: `nix-shell --pure` and `nix develop -i`, which keep none
#     of the caller's, still have ls, rm and sh (and their own rc scripts work).
#   - setup is what a build of the packages would see (nix/mk-shell.nu): it reads their
#     exports.json, so pkg-config finds what a .pc requires, `cc` finds headers and libraries
#     ($PKGS_CC, as in a build), and a package's exports.env is set (cacert's SSL_CERT_FILE).
#
# `nix develop` prepends PATH to the caller's rather than replacing it.
{
  platform,
  toolchain,
  bash,
  seed,
  # the set's base userland and bash: coreutils, findutils, grep, sed, ... but no compiler
  defaultBaseTools,
  lib,
}:
{
  name ? "repkgs-shell",
  # their bin/ goes on PATH; they and what they propagate on the search paths and cc's flags
  packages ? [ ],
  # the set's own cc wrapper, so `cc`, `c++` and the linker in the shell are the ones every
  # package here was built with. false for a shell that compiles nothing
  cc ? true,
  # more variables, and a script to evaluate on entry
  env ? { },
  shellHook ? "",
  # on PATH after the packages, before the caller's. [ ] for the packages alone: `nix-shell
  # --pure` and `nix develop -i` then miss rm, and their own rc scripts fail
  baseTools ? defaultBaseTools,
}:
let
  all = packages ++ lib.on cc [ toolchain ];
  stdenv = derivation {
    name = "${name}-stdenv";
    inherit (platform) system;
    inherit packages baseTools;
    toolchain = lib.on cc [ toolchain ];
    builder = "${seed}/bin/nu";
    args = [
      "--no-config-file"
      # the same store path as the packages' builder modules (nix/package.nix)
      "--include-path=${
        builtins.path {
          path = ../builder;
          name = "build";
        }
      }"
      ./mk-shell.nu
    ];
  };
  shell = derivation (
    {
      inherit name shellHook stdenv;
      inherit (platform) system;
      # get-env.sh walks `$outputs` to find where to write, and nix puts that variable in the
      # environment only for a derivation that names its outputs. Without it the build writes
      # nothing and `nix develop` fails with "failed to produce output path".
      outputs = [ "out" ];
      builder = "${bash}/bin/bash";
      # only reached by building the shell, which no one wants
      args = [
        "-c"
        "echo 'this is a dev shell, enter it with `nix-shell` or `nix develop`' >&2; exit 1"
      ];
    }
    // env
  );
in
shell
// {
  # Everything the shell needs, as one derivation that can be built. nixpkgs' mkShell carries
  # the same attribute, and a NixOS test that must run offline realises it to get the closure
  # into the guest's store.
  inputDerivation = derivation {
    name = "${name}-inputs";
    inherit (platform) system;
    builder = "${bash}/bin/bash";
    args = [
      "-c"
      ''printf '%s\n' $paths > $out''
    ];
    paths = all ++ [ stdenv ];
  };
}
