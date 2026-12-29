{
  package,
  pkgs,
}:
package {
  name = "libssh2";
  uses = [ "cmake" ];
  # upstream repairs in master, no release has them. As Alpine backports them: remove with 1.11.2
  patches = [
    ./CVE-2026-7598.patch
    ./CVE-2026-55199.patch
    ./CVE-2026-55200.patch
    ./unconst-backport.patch # the next one needs it
    ./CVE-2025-15661.patch
    ./symlink-status.patch # repairs the one before, not in Alpine
    ./CVE-2026-58050.patch
    ./CVE-2026-58051.patch
    ./CVE-2026-66032.patch
    ./CVE-2026-66033.patch
    ./CVE-2026-66034.patch
    ./CVE-2026-66035.patch
    ./GHSA-949f-w9qj-9q6h.patch # no CVE, and not in Alpine
    # the same: no CVE, and not in Alpine
    ./etm-padding.patch
    ./GHSA-x4g5-mgfc-cxvv.patch
    ./crypt-result.patch # without it a failed check of chacha20-poly1305 loops
  ];
  cmake.defs = {
    CRYPTO_BACKEND = "OpenSSL";
    ENABLE_ZLIB_COMPRESSION = true;
    BUILD_EXAMPLES = false;
  };
  dependencies = [
    pkgs.openssl
    pkgs.zlib
  ];
  tests.run = false; # the suite wants an ssh server (docker)
}
