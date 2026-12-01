{
  package,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "libcap";
  uses = [ "make" ];
  make.flags = [
    "lib=lib"
    "sbin=bin"
    "CC=cc"
    "GOLANG=no"
    "PAM_CAP=no" # no linux-pam yet
    "RAISE_SETFCAP=no" # setcap on the result, not in a sandbox
    # plain libraries: the run-able form copies the interpreter of a probe program into .interp,
    # the absolute store path of glibc, which no relocation rewrites in a library
    "CAPMAGICOBJ="
    "PSXMAGICOBJ="
    "MAGIC="
  ]
  ++ on platform.cross [ "BUILD_CC=cc-build" ]; # _makenames runs during the build
  buildDependencies = [ buildPkgs.bash ]; # progs/mkcapshdoc.sh
  # `make test` also executes libcap.so itself, via a PT_INTERP copied from a probe binary: ours
  # have none (crt-interp locates the loader at run time), so only the library tests
  make.testTarget = [
    "-C"
    "libcap"
    "cap_test"
  ];
  phases.after."make.test" = [
    {
      name = "test";
      run = "x ./libcap/cap_test";
    }
  ];
  platforms.os = [ "linux" ];
}
