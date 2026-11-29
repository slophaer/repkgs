# The stage2 libc ships its charmaps as a real gzip stream, not as the stored blocks of the seed gzip
#   nix-build tests/bootstrap-charmaps.nix
{
  system ? builtins.currentSystem,
}:
let
  boot = import ../bootstrap { inherit system; };
  native = boot.toolchain.${system} { };
in
derivation {
  name = "check-bootstrap-charmaps";
  inherit system;
  inherit (native) libc;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${boot.seed}/bin";
  builder = "${boot.seed}/bin/nu";
  args = [
    "--no-config-file"
    "--include-path=${./builder/lib}"
    "${./bootstrap-charmaps/test.nu}"
  ];
}
