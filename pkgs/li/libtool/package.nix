# libtool: generic library support script
{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "libtool";
  # a cross build runs the build machine's: bin/libtool records the build machine's cc, bash and coreutils
  platforms.cross = false;
  uses = [ "autotools" ];
  patches = [ ./relocatable.patch ];
  autotools.flags = [
    "--disable-ltdl-install" # don't install libltdl; libtool's macros and script work without it
  ];
  # Touch the man pages so they don't get regenerated (we don't have help2man)
  phases.before."autotools.build" = [
    {
      name = "man-uptodate";
      run = ''^touch ...(files $"($c.src)/doc/*.1")'';
    }
  ];
  # libtool and libtoolize are shell scripts that need various tools on PATH
  dependencies = [
    pkgs.m4
    pkgs.bash
    pkgs.coreutils
    pkgs.sed
    pkgs.grep
  ];
  buildDependencies = [
    buildPkgs.m4
    buildPkgs.bash
  ];
  # 76 and 129 need static libraries, and this set configures with --disable-static. 187 runs the
  # tests again, so INNER_TESTSUITEFLAGS drops them there too.
  # The tests run the built libtoolize, whose `#! /usr/bin/env sh` came after prepare's rewrite of
  # the shebangs: fix it for the tests, undo it before the install
  phases.before."autotools.test" = [
    {
      name = "build-shebangs";
      run = ''
        fix-shebangs $c.build
        load-env {TESTSUITEFLAGS: $"-j(test-jobs) 1-75 77-128 130-187 INNER_TESTSUITEFLAGS=,!runpath,!enforced"}
      '';
    }
  ];
  phases.after."autotools.test" = [
    {
      name = "build-shebangs-undo";
      run = "fix-shebangs $c.build --undo";
    }
  ];
  bin = [
    "libtool"
    "libtoolize"
  ];
}
