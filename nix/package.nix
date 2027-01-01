# The `package` function: turns a spec into a derivation, plus `.tests` with tests.separate. Unknown fields,
# build systems and phases fail at evaluation. lints/phases.luau and the build check the options of build systems.
# README.md "Writing a package" describes the fields
{
  platform,
  toolchain,
  launch,
  dlaudit,
  buildSystems,
  baseTools,
  relocTools,
  luau,
  seed,
  edit,
  pkgs,
  lib,
}:
let
  elf = platform.binfmt == "elf";
  inherit (lib)
    join
    ;
  inherit (builtins)
    all
    any
    attrNames
    concatMap
    elem
    elemAt
    filter
    foldl'
    head
    hasContext
    isAttrs
    isList
    isString
    length
    listToAttrs
    match
    ;

  # Libraries that locked packages can link but the set does not have
  inherit (builtins.fromJSON (builtins.readFile ../builder/sys-libs.json)) absent;

  builderTree = import ./builder-tree.nix;
  reserved = [
    "name"
    "features"
    "platforms"
    "version"
    "source"
    "patches"
    "uses"
    "phases"
    "buildDependencies"
    "dependencies"
    "sys"
    "bin"
    "tests"
    "exports"
    "env"
    "root"
    "cc"
    "bootstrapTools"
    "prebuilt"
    "debug"
    "install"
    "links"
    "completions"
  ];

  # Shared by all derivations of the set, so it is evaluated only once
  setCommon = {
    inherit (platform) system;
    __structuredAttrs = true;
    # A rebuild with identical output does not rebuild its dependents
    __contentAddressed = true;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    builder = "${luau}/bin/luau-host";
    # autotools uses its `install`
    inherit seed;
    # Answers for autoconf probes that would otherwise run, or be guessed when cross compiling
    CONFIG_SITE = "${../nix/config.site}";
    platform = {
      inherit (platform)
        name
        cpu
        os
        binfmt
        names
        osNames
        clangTarget
        gnuTriple
        rustTriple
        opensslTarget
        buildRustTriple
        buildTriple
        cross
        emulator
        abi
        libc
        posix
        ext
        hardening
        ;
      inherit (toolchain) sysroot;
      probe = if platform.cross then "${toolchain.sysroot}/lib/${platform.interp}" else "";
      # For `prebuilt`: true implants our dynamic linker into upstream ELF files, "ldso" starts them through
      # launch
      interp = "${toolchain.sysroot}/lib/${platform.interp}";
      launch =
        if elf then
          "${launch}/bin/launch"
        else if platform.os == "windows" then
          "${launch}/bin/launch.exe"
        else
          "";
      # The version check runs under this audit module, which reports each dlopen that finds nothing
      dlaudit = if elf then "${dlaudit}/lib/dlaudit.so" else "";
      relocStub = "${toolchain}/lib/reloc_stub.bin";
    };
  };
  phaseRe = "([a-z][a-z0-9]*)\\.([a-zA-Z][a-zA-Z-]*)";
in
# `sources` is the parsed sources.toml (nix/sources.nix) or null. It provides version and source unless
# package.nix sets them. `dir` is the package's directory, where a phase `x.y` looks for x.luau when x is no
# build system
sources0: dir: features: fn: args0:
let
  edited = if edit == null then args0 else edit args0.name args0;
  # An override can change the pin: `pin.merge = { version = "…"; }` with `hash.merge = { default = "sha256-…";
  # }`
  repinned = edit != null && sources0 != null && (edited ? pin || edited ? hash);
  sources = if repinned then sources0.repin (edited.pin or { }) (edited.hash or { }) else sources0;
  # `completions.<shell> = [ files ]` installs each file where that shell looks. bash and zsh find completions
  # by command name (`<cmd>`, `_<cmd>`), fish and nu keep the file name. A ./path beside package.nix has a store
  # hash in its name, which is dropped here
  completionDirs = {
    bash = "share/bash-completion/completions";
    zsh = "share/zsh/site-functions";
    fish = "share/fish/vendor_completions.d";
    nu = "share/nushell/vendor/autoload";
  };
  completionName =
    shell: f:
    let
      m = match "([a-z0-9]{32}-)?((.*)\\.${shell}|.*)" (baseNameOf f);
      stem = if elemAt m 2 != null then elemAt m 2 else elemAt m 1;
    in
    if shell == "bash" then
      stem
    else if shell == "zsh" then
      (if match "_.*" stem != null then stem else "_" + stem)
    else
      elemAt m 1;
  completionsInstall =
    shells:
    listToAttrs (
      concatMap (
        shell:
        map (f: {
          name = "${completionDirs.${shell}}/${completionName shell f}";
          value = f;
        }) shells.${shell}
      ) (attrNames shells)
    );
  args =
    (
      if sources == null then
        { }
      else
        {
          inherit (sources) version;
          # One tarball for all platforms, or one for each ("x86_64-linux", "aarch64-macos")
          source = if sources.has "default" then "default" else "${platform.cpu}-${platform.os}";
        }
    )
    // (
      if repinned then
        removeAttrs edited [
          "pin"
          "hash"
        ]
      else
        edited
    )
    // (
      if edited ? completions then
        { install = completionsInstall edited.completions // (edited.install or { }); }
      else
        { }
    );
  inherit (args) name;
  uses = args.uses or [ ];
  fail = msg: throw "${name}: ${msg}";

  unknownUses = filter (u: !(buildSystems ? ${u})) uses;
  # Fields with a fixed set of sub-fields, so that a typo in them is an error too
  subFields = {
    tests = [
      "run"
      "separate"
      "parallel"
      "version"
      "dlopen"
      "dependencies"
    ];
    cc = [
      "cflags"
      "cxxflags"
      "ldflags"
      "hardening"
    ];
    completions = attrNames completionDirs;
  };
  subKeys =
    prefix: set:
    if isAttrs set then
      concatMap (
        k:
        let
          path = "${prefix}.${k}";
        in
        if !(elem k subFields.${prefix}) then
          [ path ]
        else if subFields ? ${path} then
          subKeys path set.${k}
        else
          [ ]
      ) (attrNames set)
    else
      [ ];
  # `tool` and `deps` only exist for build systems that declare them. The build checks the other options
  unknownInputs = concatMap (
    u:
    map (k: "${u}.${k}") (
      filter (k: args ? ${u}.${k} && !(buildSystems.${u}.defaults null ? ${k})) [
        "tool"
        "deps"
      ]
    )
  ) uses;
  # `cmake = on cond { … }` leaves { } on the other platforms, which is not an unknown field
  unknownFields =
    filter (k: args.${k} != { }) (attrNames (removeAttrs args (reserved ++ uses)))
    ++ unknownInputs
    ++ (if args ? tests then subKeys "tests" args.tests else [ ])
    ++ (if args ? cc then subKeys "cc" args.cc else [ ])
    ++ (if args ? completions then subKeys "completions" args.completions else [ ]);
  # Natively, a library among the build tools or a tool among the libraries would work and go unnoticed
  wrongPlatform =
    map (d: "dependencies: ${d.pname} is built for ${d.platform}") (
      filter (d: (d.platform or platform.name) != platform.name) (args.dependencies or [ ])
    )
    ++ map (d: "buildDependencies: ${d.pname} is built for ${d.platform}") (
      filter (d: (d.platform or platform.system) != platform.system) (args.buildDependencies or [ ])
    );
  # Decides `supported` without evaluating the derivation (docs/design.md)
  badCpu = args ? platforms.cpu && !(elem platform.cpu args.platforms.cpu);
  badOs = args ? platforms.os && !(elem platform.os args.platforms.os);
  badAbi = args ? platforms.abi && !(elem platform.abi args.platforms.abi);
  badLibc = args ? platforms.libc && !(elem platform.libc args.platforms.libc);
  needsPosix = (args.platforms.posix or false) && !platform.posix;
  nativeOnly = (args.platforms.cross or true) == false && platform.cross;
  bsReasons = filter (r: r != null) (map (u: buildSystems.${u}.unsupported) uses);
  # A `source` without string context is a key of sources.toml. Paths and derivations are the source itself
  sourceKey =
    let
      s = args.source or null;
    in
    if isString s && !hasContext s then s else null;
  noTarball = sourceKey != null && !(sources.has sourceKey);
  src = if sourceKey != null then sources.fetch sourceKey else args.source;
  unsupportedDeps = filter (d: !(d.supported or true)) (
    common.dependencies
    ++ (args.buildDependencies or [ ])
    ++ concatMap (u: buildSystems.${u}.tools spec) uses
  );
  unsupportedReason =
    if badCpu then
      "${name}: not for ${platform.cpu} (platforms.cpu)"
    else if badOs then
      "${name}: not for ${platform.os} (platforms.os)"
    else if badAbi then
      "${name}: not for the ${platform.abi} ABI (platforms.abi)"
    else if badLibc then
      "${name}: not on ${platform.libc} (platforms.libc)"
    else if needsPosix then
      "${name}: needs a POSIX system (platforms.posix)"
    else if nativeOnly then
      "${name}: runs its own binaries while installing, cannot be cross-built (platforms.cross)"
    else if bsReasons != [ ] then
      "${name}: ${head bsReasons}"
    else if noTarball then
      "${name}: sources.toml has no '${sourceKey}' source"
    else if unsupportedDeps != [ ] then
      "${name} -> ${(head unsupportedDeps).unsupportedReason}"
    else
      null;
  supported = unsupportedReason == null;
  unknownPlatformKeys = attrNames (
    removeAttrs (args.platforms or { }) [
      "cpu"
      "os"
      "abi"
      "libc"
      "posix"
      "cross"
    ]
  );

  # Checks the declaration only. nix/features.nix checks the values
  badFeatures =
    if args ? features then
      filter (
        n:
        let
          d = args.features.${n};
          t = builtins.typeOf d.default;
        in
        !(
          isAttrs d
          && d ? default
          &&
            removeAttrs d [
              "default"
              "values"
              "doc"
            ] == { }
          && elem t [
            "bool"
            "string"
            "list"
            "int"
          ]
          && (
            !(d ? values)
            || isList d.values && all (v: elem v d.values) (if t == "list" then d.default else [ d.default ])
          )
        )
      ) (attrNames args.features)
    else
      [ ];
  checks =
    if badFeatures != [ ] then
      fail "features ${toString badFeatures}: want { default (bool, string, list or int), values? (a list the default is from), doc? }"
    else if unknownUses != [ ] then
      fail "unknown build systems ${toString unknownUses} (have: ${toString (attrNames buildSystems)})"
    else if unknownFields != [ ] || unknownPlatformKeys != [ ] then
      fail "unknown fields ${toString (unknownFields ++ map (k: "platforms.${k}") unknownPlatformKeys)}"
    else if wrongPlatform != [ ] then
      fail (join "; " wrongPlatform)
    else if unknownSys != [ ] then
      fail "sys: no package ${toString unknownSys}. Correct the name, or add it to `absent` in builder/sys-libs.json"
    else
      true;

  # With only `install` or `links` (prebuilt binaries, data) no phase is needed. `phases` is the whole list, or
  # edits to the phases of the first build system:
  #   { before.<phase> = [..]; after.<phase> = [..]; replace.<phase> = phase | [..]; remove = [..]; }
  phases =
    if (args.phases or [ ]) == [ ] then
      if length uses == 1 then
        buildSystems.${head uses}.phases
      else if uses == [ ] && (args ? install || args ? links) then
        [ ]
      else
        fail "'phases' is required with more than one build system (a list, or edits to the first one's)"
    else if isList args.phases then
      args.phases
    else
      let
        e = args.phases;
        known = buildSystems.${head uses}.phases;
        # An edit disabled with `on cond [ … ]` can name a phase of another platform's build system
        nonEmpty = set: filter (n: set.${n} != [ ]) (attrNames set);
        named =
          nonEmpty (e.before or { })
          ++ nonEmpty (e.after or { })
          ++ attrNames (e.replace or { })
          ++ (e.remove or [ ]);
        unknown = filter (n: !elem n known) named;
        bad = filter (
          n:
          !elem n [
            "before"
            "after"
            "replace"
            "remove"
          ]
        ) (attrNames e);
        asList = x: if isList x then x else [ x ];
      in
      if bad != [ ] then
        fail "phases: unknown edit ${head bad} (before, after, replace, remove)"
      else if unknown != [ ] then
        fail "phases: ${head unknown} is not a phase of ${head uses} (${toString known})"
      else
        concatMap (
          p:
          if elem p (e.remove or [ ]) then
            [ ]
          else
            asList (e.before.${p} or [ ]) ++ asList (e.replace.${p} or p) ++ asList (e.after.${p} or [ ])
        ) known;
  testsRun = args.tests.run or true;
  # `stack` lists tools that are built with the build system itself. A member only gets the members before it,
  # other packages get all of them
  stackBefore =
    stack:
    let
      r =
        foldl' (a: p: if a.hit || p.pname == name then a // { hit = true; } else a // { l = a.l ++ [ p ]; })
          {
            hit = false;
            l = [ ];
          }
          stack;
    in
    r.l;
  # With tests.separate the build skips the test phases and keeps its tree in the output `tree`. `<pkg>.tests`
  # restores that tree and runs only the tests, so a failing test does not fail the package and a retry does not
  # rebuild it
  separate = args.tests.separate or false;
  # Tools for the tests only. With tests.separate the build does not depend on them, which lets the base tools
  # test with perl, itself built with them
  testDeps = if testsRun then args.tests.dependencies or [ ] else [ ];

  # A phase is inline { name; run; }, "<build system>.<verb>", or "<module>.<verb>" from <module>.luau beside
  # package.nix. main.luau skips the test phases when tests are disabled or separate, or when this machine
  # cannot run the target's programs
  phaseList = map (
    s:
    let
      p = match phaseRe s;
      name = elemAt p 0;
    in
    if isAttrs s then
      { inherit (s) name run; }
    else if p == null then
      fail "phase '${s}' is not <build system or module>.<phase>"
    else if elem name uses || builtins.pathExists (dir + "/${name}.luau") then
      s
    else
      fail "phase '${s}': no '${name}' in uses and no ${name}.luau beside package.nix"
  ) phases;
  moduleNames = foldl' (
    acc: s:
    let
      name = head (match phaseRe s);
    in
    if isAttrs s || elem name (uses ++ acc) then acc else acc ++ [ name ]
  ) [ ] (if args ? phases then phaseList else [ ]);
  # Each module gets its own store path, so that other files in the directory are not inputs
  modules = listToAttrs (
    map (m: {
      name = m;
      value = "${
        builtins.path {
          path = dir;
          name = "module";
          filter = p: _: baseNameOf p == "${m}.luau";
        }
      }/${m}.luau";
    }) moduleNames
  );

  # Build systems can set this too (pyapp, for wheels)
  prebuilt = args.prebuilt or (any (u: buildSystems.${u}.prebuilt == true) uses);
  # Puts DWARF into the `debug` output. Set it to false when a build cannot be made to keep DWARF
  debug = args.debug or (prebuilt == false);
  # null means there is no sources.toml, and all dependencies are listed by hand
  sys = args.sys or (if sources == null then null else sources.sys);
  unknownSys = filter (n: !(pkgs ? ${n} || elem n absent)) (if sys == null then [ ] else sys);
  lockDirs = if sources == null || sourceKey == null then null else sources.lockDirs sourceKey;
  # null from `when` (nix/lib.nix) means that the definition is not passed
  givenDefs =
    o:
    if o ? defs then
      o // { defs = removeAttrs o.defs (filter (n: o.defs.${n} == null) (attrNames o.defs)); }
    else
      o;
  spec =
    removeAttrs args [
      "source"
      "patches"
      "buildDependencies"
      "dependencies"
      "bootstrapTools"
    ]
    // (if args ? tests then { tests = removeAttrs args.tests [ "dependencies" ]; } else { })
    // listToAttrs (
      map (u: {
        name = u;
        value = givenDefs (buildSystems.${u}.defaults src // (args.${u} or { }));
      }) uses
    )
    // {
      # sys_libs.luau checks the lock file against `sys`
      inherit
        prebuilt
        debug
        sys
        ;
      phases = phaseList;
    }
    // (if lockDirs == null then { } else { lock_dirs = lockDirs; })
    # Phases read the resolved values as `b.spec.features.tls`
    // (if features == { } then { } else { inherit features; });
  # The base tools go last on PATH, and only once: a build system that lists the seed as its `sh` must not put
  # toybox before coreutils and grep
  buildDeps =
    { tests, base }:
    filter (d: !(elem d base)) (
      [ toolchain ]
      ++ (args.buildDependencies or [ ])
      ++ tests
      ++ (if prebuilt == true then relocTools else [ ])
      ++ concatMap (u: buildSystems.${u}.tools spec ++ stackBefore buildSystems.${u}.stack) uses
    )
    ++ base;
  tree = builderTree {
    inherit uses;
    texts =
      map (m: builtins.readFile (dir + "/${m}.luau")) moduleNames
      ++ map (s: builtins.unsafeDiscardStringContext s.run) (filter isAttrs phaseList);
  };
  mainArgs = [
    "${tree}/main.luau"
    "${tree}"
  ];
  common = setCommon // {
    inherit src;
    inherit (args) version;
    patches = args.patches or [ ];
    inherit spec modules;
    buildDependencies = buildDeps {
      tests = if separate then [ ] else testDeps;
      base = if args.bootstrapTools or false then baseTools.bootstrap else baseTools.full;
    };
    # `sys` names libraries that the lock files can link (builder/sys_libs.luau). If the set does not support
    # one on this platform, the locked package uses its vendored copy or goes without
    dependencies =
      (args.dependencies or [ ])
      ++ map (n: pkgs.${n}) (filter (n: pkgs.${n}.supported or false) (if sys == null then [ ] else sys))
      ++ concatMap (u: buildSystems.${u}.dependencies) uses;
  };
  drv = derivation (
    common
    // {
      name = if platform.cross then "${name}-${platform.name}" else name;
      outputs = [
        "out"
        "debug"
      ]
      ++ (if separate then [ "tree" ] else [ ]);
      args = mainArgs;
    }
  );
  testsDrv = derivation (
    common
    // {
      name = "${drv.name}-tests";
      outputs = [ "out" ];
      buildDependencies = buildDeps {
        tests = testDeps;
        base = baseTools.full;
      };
      package = drv.out;
      args = mainArgs ++ [
        "--from-tree"
        "${drv.tree}"
      ];
    }
  );
in
assert checks;
drv
// {
  pname = name;
  platform = platform.name;
  # For `variant`
  args = args0;
  sources = sources0;
  decl = args0.features or { };
  inherit dir features fn;
  inherit supported unsupportedReason;
}
// (if separate then { tests = testsDrv; } else { })
// (
  if supported then
    { }
  else
    listToAttrs (
      map
        (n: {
          name = n;
          value = throw unsupportedReason;
        })
        (
          [
            "drvPath"
            "outPath"
            "tests"
          ]
          ++ drv.outputs
        )
    )
)
