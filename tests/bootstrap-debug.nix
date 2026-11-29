# The stage2 libc and runtimes split their ELF files as a package does: every package links them
#   nix-build tests/bootstrap-debug.nix
{
  system ? builtins.currentSystem,
}:
let
  boot = import ../bootstrap { inherit system; };
  native = boot.toolchain.${system} { };
in
derivation {
  name = "check-bootstrap-debug";
  inherit system;
  libc = native.libc;
  libcDebug = native.libc.debug or "";
  runtimes = native.runtimes;
  runtimesDebug = native.runtimes.debug or "";
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${boot.seed}/bin";
  builder = "${boot.seed}/bin/nu";
  args = [
    "--no-config-file"
    "--include-path=${./builder/lib}"
    "${./bootstrap-debug/test.nu}"
  ];
}
