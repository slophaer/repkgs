# libcap's libraries are plain libraries: no interpreter, so no store path of glibc in them
#   nix-build tests/libcap.nix
{
  system ? builtins.currentSystem,
}:
let
  set = import ../nix/set.nix { inherit system; };
  seed = set.bootstrap.seed;
in
derivation {
  name = "check-libcap";
  inherit system;
  pkg = set.pkgs.libcap;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${seed}/bin";
  builder = "${seed}/bin/nu";
  args = [
    "--no-config-file"
    "--include-path=${./builder/lib}"
    "${./libcap/test.nu}"
  ];
}
