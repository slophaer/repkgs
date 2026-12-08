# libgit2-local, and the nu that links it, load no library of ssh or tls
#   nix-build tests/libgit2-local.nix
{
  system ? builtins.currentSystem,
}:
let
  set = import ../nix/set.nix { inherit system; };
  seed = set.bootstrap.seed;
in
derivation {
  name = "check-libgit2-local";
  inherit system;
  pkg = set.pkgs.libgit2-local;
  nushell = set.pkgs.nushell;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${seed}/bin";
  builder = "${seed}/bin/nu";
  args = [
    "--no-config-file"
    "--include-path=${./builder/lib}"
    "${./libgit2-local/test.nu}"
  ];
}
