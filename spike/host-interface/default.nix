# finish.star against builder/finish.nu on real packages: `nix-build spike/host-interface -A jq.star`.
#   raw   the package's own script with `finish` replaced: a tar of what the phases installed
#   nu    prepare, that tree again, then builder/finish.nu
#   star  prepare, that tree again, then finish.star
# All outputs are content-addressed and have the name of the package, so when finish.star does the same as
# finish.nu, `star` has the store path of `nu` and of the package itself.
{
  system ? builtins.currentSystem,
  set ? import ../../nix/set.nix { inherit system; },
  # another value runs `nu` and `star` again, to time them
  round ? "",
}:
let
  inherit (builtins)
    concatStringsSep
    elemAt
    filter
    genList
    head
    isAttrs
    isString
    length
    listToAttrs
    match
    split
    ;
  rig = import ../../pkgs/ri/rig/build.nix { inherit system; };
  luau = set.pkgs.luau-host;
  luauModules = builtins.path {
    path = ./luau;
    name = "finish-luau";
    filter = p: _: match ".*\\.luau" p != null;
  };
  star = builtins.path {
    path = ./.;
    name = "finish-star";
    filter = p: _: match ".*\\.star" p != null;
  };

  # done to the installed tree before finish. `odd` must pass and give the same store path, the others
  # must stop both
  changes = {
    odd = ''
      let o = (ctx).out
      mkdir $"($o)/bin" $"($o)/share/man/man1" $"($o)/share/doc/x" $"($o)/lib/cmake/Odd" $"($o)/lib/sub dir"
      $"#!/bin/sh\nprefix='($o)'\nexec_prefix=($o)\necho ''${prefix}/lib ($o)/include\n" | save $"($o)/bin/odd-config"
      "#!/usr/bin/env sh\necho hi\n" | save $"($o)/bin/odd-env"
      $"#!(which sh | get 0.path)\necho tool\n" | save $"($o)/bin/odd-tool"
      "#! /usr/bin/env no-such-program -x\n" | save $"($o)/bin/odd-none"
      ^chmod 755 ...(glob $"($o)/bin/odd-*")
      ^ln -s $"($o)/bin/odd-config" $"($o)/bin/odd-abs"
      ^ln -s odd-env $"($o)/bin/odd-rel"
      ^ln -s ../share/man $"($o)/lib/up"
      $"see ($o)/lib" | save $"($o)/share/man/man1/odd.1"
      ^gzip $"($o)/share/man/man1/odd.1"
      "junk" | save $"($o)/lib/libodd.la"
      "doc" | save $"($o)/share/doc/x/y"
      $"set\(D ($o)/lib)\nfind_dependency\( ZLIB)\n" | save $"($o)/lib/cmake/Odd/OddConfig.cmake"
      "secret" | save $"($o)/lib/sub dir/locked"
      ^chmod 0111 $"($o)/lib/sub dir/locked"
    '';
    prefix = ''mkdir $"((ctx).out)/share"; $"x((ctx).out)y" | save $"((ctx).out)/share/names"'';
    locked = ''mkdir $"((ctx).out)/share"; $"x((ctx).out)y" | save $"((ctx).out)/share/names"; ^chmod 0111 $"((ctx).out)/share/names"'';
    binary = ''mkdir $"((ctx).out)/share"; (0x[ff 00 fe] ++ ((ctx).out | into binary)) | save $"((ctx).out)/share/blob"'';
    dangles = ''^ln -s nowhere $"((ctx).out)/lib/gone"'';
    leaves = ''^ln -s /etc/passwd $"((ctx).out)/lib/passwd"'';
    lib64 = ''mkdir $"((ctx).out)/lib64"'';
    pch = ''"x" | save $"((ctx).out)/lib/x.pch"'';
    nobin = ''$env.PKGS_CTX = ($env.PKGS_CTX | upsert spec.bin [no-such-bin])'';
    version = ''$env.PKGS_CTX = ($env.PKGS_CTX | upsert spec.version "98.76")'';
    empty = ''rm -rf (ctx).out'';
  };

  variants =
    name: change:
    let
      pkg = set.pkgs.${name};
      lines = filter isString (split "\n" pkg.script);
      starts = l: match "(note phase .*|if \\(ctx\\)\\.testsRun \\{)" l != null;
      # prelude, prepare and the setups: what stands before the first phase
      firstPhase = head (filter (i: starts (elemAt lines i)) (genList (i: i) (length lines)));
      before = concatStringsSep "\n" (genList (elemAt lines) firstPhase);
      phases = concatStringsSep "\n" (filter (l: match "finish( --keep-tree)?" l == null) lines);
      # prepare again gives the environment and `ctx`; the tree comes from `raw`
      again = ''
        ${before}
        ^bsdtar -xpf ${raw} -C $env.NIX_BUILD_TOP
        ${change}
        let started = (date now)
      '';
      done = what: "\nprint -e $\"FINISH ${what} ${name} ((date now) - $started | into int | $in // 1_000_000) ms\"";
      nuArgs = genList (elemAt pkg.drvAttrs.args) (length pkg.drvAttrs.args - 1);
      raw = derivation (
        pkg.drvAttrs
        // {
          name = "raw-${name}";
          outputs = [ "out" ];
          args = nuArgs ++ [
            ''
              ${phases}
              cd $env.NIX_BUILD_TOP
              let trees = ([prefix shebangs] | where { path exists })
              ^bsdtar -cf (attrs).outputs.out ...$trees
            ''
          ];
        }
      );
      with' = tail: derivation (
          pkg.drvAttrs
          // {
            inherit round;
            # without the output `tree` of tests.separate
            outputs = [
              "out"
              "debug"
            ];
            args = nuArgs ++ [ (again + tail) ];
          }
        );
    in
    {
      inherit pkg raw;
      nu = with' ("finish" + done "nu");
      star = with' (
        ''
          {ctx: $env.PKGS_CTX, attrs: (attrs), store: $env.NIX_STORE, top: $env.NIX_BUILD_TOP} | to json -r | save $"($env.NIX_BUILD_TOP)/build.json"
          ^${rig}/bin/rig ${star}/main.star $"($env.NIX_BUILD_TOP)/build.json"
        ''
        + done "star"
      );
      luau = with' (
        ''
          {ctx: $env.PKGS_CTX, attrs: (attrs), store: $env.NIX_STORE, top: $env.NIX_BUILD_TOP} | to json -r | save $"($env.NIX_BUILD_TOP)/build.json"
          ^${luau}/bin/luau-host ${luauModules}/main.luau $"($env.NIX_BUILD_TOP)/build.json"
        ''
        + done "luau"
      );
    };
in
{
  luau-host = luau;
  # the inline steps of every package against types.Step, before any of them is built. Lines are those of the step
  luau-steps =
    let
      stepsOf =
        name:
        let
          pkg = builtins.tryEval set.pkgs.${name};
          phases = if pkg.success then pkg.value.drvAttrs.spec.phases or [ ] else [ ];
        in
        map (s: {
          file = "${name}.${s.name}.luau";
          # a step may name store paths. The checker does not need them built
          text = builtins.unsafeDiscardStringContext s.luau;
        }) (filter (s: isAttrs s && s ? luau) phases);
    in
    derivation {
      name = "luau-steps";
      inherit system;
      __structuredAttrs = true;
      steps = builtins.concatMap stepsOf (builtins.attrNames (removeAttrs set.pkgs [ "luau-host" ]));
      builder = "${set.bootstrap.seed}/bin/nu";
      args = [
        "-c"
        ''
          $env.PATH = ["${set.bootstrap.seed}/bin"]
          let a = (open $env.NIX_ATTRS_JSON_FILE)
          ^cp -r ${luauModules} work
          ^chmod -R u+w work
          cd work
          let prefix = (open --raw step_prefix.luau | parse -r '(?s)\nreturn "(?<v>.*)"' | get 0.v)
          for s in $a.steps { $"local types = require\('./types'); ($prefix)($s.text)\nend" | save $s.file }
          let r = (^${luau}/bin/luau-analyze --mode=strict ...($a.steps | get file) | complete)
          print -e ($r.stdout + $r.stderr | str replace -a "./" "" | str replace -ar '(?m)^(.*LocalUnused.*)\n' "")
          if $r.exit_code != 0 { exit 1 }
          $"($a.steps | length) steps\n" | save $a.outputs.out
        ''
      ];
    };
  # every module against types.luau
  luau-check = derivation {
    name = "luau-check";
    inherit system;
    builder = "${set.bootstrap.seed}/bin/sh";
    args = [
      "-c"
      "cd ${luauModules} && for f in *.luau; do ${luau}/bin/luau-analyze --mode=strict $f || bad=1; done; [ -z \"$bad\" ] && echo ok >$out"
    ];
  };
}
// listToAttrs (
  map
    (name: {
      inherit name;
      value = variants name "" // {
        changed = builtins.mapAttrs (_: variants name) changes;
      };
    })
    [
      "jq"
      "zlib"
      "xz"
      "ncurses"
      "zstd"
      "openssl"
      "bc"
      "fd"
    ]
)
