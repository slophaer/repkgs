# Builder behaviour: every directory here is a test. Its test.nu runs under the seed's nu with
# builder/ and lib/ on the include path and $env.fixtures set to the directory. One with a
# package.nix is first built as out-of-tree package test-<name> ($env.pkg, $env.debug), so each test
# needs only its own toolchain. An env.nix, a function of the set, adds variables to the check.
# `nix-build tests/builder -A <name>`, `repkgs test` for all.
{
  system ? builtins.currentSystem,
  platform ? system,
}:
let
  inherit (builtins)
    readDir
    mapAttrs
    pathExists
    removeAttrs
    attrNames
    filter
    listToAttrs
    ;
  dirs = removeAttrs (readDir ./.) [
    "lib"
    "default.nix"
  ];
  tests = mapAttrs (n: _: ./. + "/${n}") dirs;
  isPackage = n: pathExists (tests.${n} + "/package.nix");
  # as test-<name>: a bare `go` would replace the set's go, which the go build system runs
  set = import ../../nix/set.nix {
    inherit system platform;
    packages = listToAttrs (
      map (n: {
        name = "test-${n}";
        value = tests.${n};
      }) (filter isPackage (attrNames tests))
    );
  };
  seed = set.bootstrap.seed;
  sep = builtins.fromJSON "\"\\u001e\"";
in
mapAttrs (
  name: dir:
  derivation (
    {
      name = "check-${name}";
      inherit system;
      __contentAddressed = true;
      outputHashMode = "recursive";
      outputHashAlgo = "sha256";
      PATH = "${seed}/bin";
      fixtures = dir;
      builder = "${seed}/bin/nu";
      # nu separates include dirs with \x1e. binfmt/elf: the `use binfmt.nu` of finish.nu
      args = [
        "--no-config-file"
        "--include-path=${../../builder}${sep}${../../builder}/binfmt/elf${sep}${./lib}"
        "${dir}/test.nu"
      ];
    }
    // (
      if isPackage name then
        rec {
          pkg = set.pkgs."test-${name}";
          inherit (pkg) debug;
          src = "${dir}/src";
        }
      else
        { }
    )
    // (
      # exports.json `bin`: what bin/ holds after the build
      if name == "bin" then
        {
          inherit (set.pkgs) jq zlib;
        }
      else
        { }
    )
    // (
      if name == "prefix" then
        assert (set.pkgs.wine.args.prefix or null) == "/usr";
        assert !(builtins.elem "--prefix=/usr" set.pkgs.wine.args.autotools.flags);
        assert !(builtins.elem "prefix=$(out)" (set.pkgs.wine.args.autotools.installFlags or [ ]));
        { }
      else
        { }
    )
    // (if pathExists (dir + "/env.nix") then import (dir + "/env.nix") set else { })
    // (
      if
        builtins.elem name [
          "sysroot"
          "unwinder"
          "glibc-prefix-map"
        ]
      then
        {
          sysrootRecipe = ../../bootstrap/sysroot.nu;
          glibcRecipe = ../../pkgs/gl/glibc/bootstrap.nu;
          bootstrapLib = ../../bootstrap/lib.nu;
          bootstrapGlob = ../../builder/glob.nu;
          bootstrapLog = ../../builder/log.nu;
        }
      else
        { }
    )
  )
) tests
