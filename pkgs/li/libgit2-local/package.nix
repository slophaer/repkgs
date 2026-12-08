# libgit2 for the programs that read repositories on the disk (nushell's `fff-search`). It has no
# ssh and no https, so libssh2 and libssl stay out of its closure. It keeps the name libgit2, which
# nix/package.nix and sys-libs.nu match against [pin] sys.
{ variant, pkgs }:
variant pkgs.libgit2 {
  name.set = "libgit2";
  cmake.defs.merge = {
    USE_SSH = false;
    USE_HTTPS = false;
    # the default takes its digest from the https library
    USE_SHA256 = "Builtin";
  };
  dependencies.remove = [
    "openssl"
    "libssh2"
  ];
}
