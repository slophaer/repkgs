# automake: generates Makefile.in from Makefile.am
{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "automake";
  # a cross build runs the build machine's: perl and sh scripts that record the build machine's bash
  platforms.cross = false;
  uses = [ "autotools" ];
  patches = [ ./relocatable.patch ];
  # perl scripts that invoke autoconf and m4
  dependencies = [
    pkgs.perl
    pkgs.autoconf
  ];
  buildDependencies = [
    buildPkgs.perl
    buildPkgs.autoconf
  ];
  # the yacc of seed 4 is broken, so the yacc tests fail instead of skipping. toybox's tar cannot
  # read the ustar archives of `make dist`, bsdtar can
  tests.dependencies = [
    buildPkgs.bison
    buildPkgs.libarchive
  ];
  # configure sets this only when it probes, and a restored config.cache skips the probe
  autotools.flags = [ "AM_TEST_RUNNER_SHELL=${buildPkgs.bash}/bin/bash" ];
  phases.before."autotools.test" = [
    {
      name = "tests-tools";
      run = ''
        mkdir $"($c.build)/tools"
        ^ln -s (^which bsdtar | str trim) $"($c.build)/tools/tar"
        load-env {PATH: ($env.PATH | prepend $"($c.build)/tools")}
        # objcxx-*: clang has no GNU libobjc: "undefined symbol: __gnu_objc_personality_v0"
        # am-prog-cc-c-o, ccnoco, ccnoco-lib: they run `$CC -v || exit 1`; gcc accepts that,
        # clang links with no input: "ld.lld: error: undefined symbol: main"
        let mk = $"($c.build)/Makefile"
        open --raw $mk | lines | where { |l| $l !~ 't/(objcxx-(minidemo|deps)|am-prog-cc-c-o|ccnoco|ccnoco-lib)[.]sh' } | str join "\n" | $in + "\n" | save -f $mk
      '';
    }
  ];
  bin = [
    "automake"
    "aclocal"
  ];
}
