# repkgs

An experimental package set on stock Nix. It keeps the store and the language and changes what
goes into a derivation. The *re-* is for relocatable, reproducible, and having another go at
nixpkgs.

- **One toolchain.** A single LLVM (clang, lld, compiler-rt, libc++) targets every platform.
  Cross compiling is `--argstr platform riscv64-linux`, not a second compiler.
- **Relocatable outputs.** Binaries find their libraries relative to themselves. A store path
  copied elsewhere still runs, and upstream prebuilt binaries get the same treatment.
- **Nushell builders.** No bash, no setup hooks, no string-typed phases. A build system is a
  small nu module with `configure`, `build`, `test` and `install` phases.
- **A compile cache below Nix.** `cc`, `rustc`, `go` and configure probes are cached by content
  on the host, across derivations. Change a recipe and the derivation rebuilds, but almost
  nothing recompiles. The cache is a socket in the sandbox and not an input, so `.drv` hashes
  are the same with or without it.
- **Cheap evaluation.** A package is a small attribute set that gets its arguments by name, as
  with `callPackage`. There are no overlays and no per-package fixpoints. Overrides are one
  directory tree, out-of-tree packages one argument. The 175 packages repkgs shares with
  nixpkgs instantiate in 0.4 s and 44 MB where nixpkgs needs 10 s and 570 MB.
  [docs/eval.md](docs/eval.md) has the method, the [graphs](https://github.com/Mic92/repkgs/releases/tag/eval-2026-09-19)
  and what the comparison does not show.
- **Short bootstrap.** A small static seed reaches glibc in two stages. Rust, Go, Zig, GHC and
  OpenJDK are then built from source, each starting from its upstream binary.

[docs/design.md](docs/design.md) explains why for each of these. [docs/plan.md](docs/plan.md)
is what comes next.

## Try it

The daemon needs Nix master with [NixOS/nix#16459](https://github.com/NixOS/nix/pull/16459);
[#16465](https://github.com/NixOS/nix/pull/16465) and
[#16477](https://github.com/NixOS/nix/pull/16477) recommended (CA rebuilds after gc). [nix/nix](nix/nix/default.nix)
builds it (`nix-build nix/nix`, flake `packages.x86_64-linux.nix`). On NixOS:

```nix
nix.package = inputs.repkgs.packages.${pkgs.system}.nix; # or: import "${repkgs}/nix/nix" { inherit pkgs; }
nix.settings = {
  experimental-features = [ "nix-command" "ca-derivations" "dynamic-derivations" "recursive-nix" ];
  system-features = [ "builder-rpc-v0" "big-parallel" "kvm" "nixos-test" "benchmark" ];
};
```

Then:

```console
$ nix-build -A jq                                   # for this machine
$ nix-build -A jq --argstr platform aarch64-linux   # cross
$ nix-build -A ripgrep -A fd -A deno -A pandoc      # cargo, prebuilt, haskell …
$ nix-build bootstrap -A stage2.x86_64.cc           # just the toolchain
```

The first build fetches the seed and builds the toolchain. Everything after that is incremental.

`repkgs` (on PATH with direnv) wraps the common tasks; [tools/repkgs/README.md](tools/repkgs/README.md)
has all of them:

```console
$ repkgs build jq                        # through the compile cache (repkgs cache start)
$ repkgs build --for aarch64-linux jq    # cross
$ repkgs test jq                         # jq.tests
$ repkgs dev jq                          # a failing build by hand, in a tree that stays
$ repkgs info deno                       # version, build systems, platform support
```

## Writing a package

A package is a directory with two files:

```
pkgs/li/libpng/
├── package.nix     how to build it
└── sources.toml    where it comes from: upstream id, URL template, pinned version and hash
```

```nix
{ package, pkgs }:
package {
  name = "libpng";
  uses = [ "cmake" ];
  cmake.defs = { PNG_STATIC = false; PNG_TOOLS = true; };
  dependencies = [ pkgs.zlib ];
}
```

`sources.toml` supplies version and tarball. `uses` names the build system, and the build system
brings its tools, its phases (configure, build, test, install) and its options. Options
are things like `cmake.defs` above, `cargo.features` or `go.tags`, and every build system has
`<name>.tool` to swap the program itself (`cargo.tool = buildPkgs.rust-bootstrap`).
`repkgs options cmake` lists them. Their names and types are checked at evaluation time, so a typo is an error instead of an
attribute nobody reads.

A definition for some platforms only is `cmake.defs.POLLER = when (platform.os == "windows") "epoll"`:
elsewhere it is null, and null is not passed (`meson.defs` too). Lists have `++ on cond [ … ]`.

A package with build-time tools and its tests turned off, curl:

```nix
{ package, pkgs, buildPkgs }:
package {
  name = "curl";
  uses = [ "cmake" ];
  cmake.defs = { CURL_USE_OPENSSL = true; CURL_CA_PATH = "/etc/ssl/certs"; };
  dependencies = [ pkgs.openssl pkgs.zlib pkgs.zstd ];   # linked, target platform
  buildDependencies = [ buildPkgs.perl ];                # run during the build, build platform
  tests.run = false;                                     # the suite wants python and minutes
  # tests.dependencies = [ buildPkgs.perl ];             # tools only the suite needs
}
```

Dependencies are found through the ordinary search paths (`-I`, `-L`, pkg-config, cmake), so
the package says nothing more about them. The build tools' python modules, with what they
propagate, are on `PYTHONPATH` in every build, so meson's `python.find_installation(modules: …)`
and code generators find them. bindgen gets the toolchain's target, sysroot and the dependencies'
headers through `BINDGEN_EXTRA_CLANG_ARGS`. `buildLibraries = [ buildPkgs.elfutils ]` names
libraries the build machine's compiler links (`CC_FOR_BUILD`, a kernel's `HOSTCC`): their
headers, libraries and `.pc` files reach that compiler and `PKG_CONFIG_FOR_BUILD`, and what links
them runs during the build. Natively that compiler is `cc`, so it sees them after the
dependencies. `patches = [ ./x.patch ]` are applied after unpacking.
`bin = [ "rg" ]` names the executables when they differ from the package name; the set exposes
the list (after overrides) as `pkgs.<name>.bin`, null when the package declares none.
Libraries in `[pin] sys` (written by uptrack from the lock files) are linked, not run: a launcher
puts an ordinary dependency's `bin/` on `PATH`, but not theirs. `sysTools = [ "sqlite" ]` names
the ones whose programs the package runs at run time.

`exports.json` lists in `bin` the executables `bin/` holds after the build, without hidden
launchers, Windows DLLs or the platform's executable suffix. A consumer that links names reads
them there.

A patch that is an upstream commit says so in its message, `(cherry picked from commit <sha>)` or
DEP-3 `Origin: upstream`, and the SBOM (`set.sbom`) lists it as a backport with a link to the
commit; any other patch is the package's own. A package without sources.toml tells the SBOM
where its source is from: `upstream = { purl = "pkg:…"; }`, or `sourceOf = { package =
pkgs.systemd; subpath = "hwdb.d"; }` when it builds from another package's source.

`license = "Apache-2.0 OR MIT";` names the licence of the package's source as an SPDX expression
(`MIT`, `GPL-3.0-or-later`, `GPL-2.0-only WITH Classpath-exception-2.0`, `LicenseRef-<x>` for one
SPDX has no id for). The set exposes it as `pkgs.<name>.license`, null when the recipe says none,
so `builtins.mapAttrs (_: p: p.license) set.pkgs` lists the licences without a build. Like
`upstream` it is a record, not a build input: setting it changes no derivation. The key is
optional. A wrong type, or a string that is not an expression (a lower-case `or`, a dangling
`AND`, unbalanced brackets), is an error at evaluation; the ids are not checked against the SPDX
list. A set that wants every recipe licensed checks `license != null` itself. A recipe in another
repository writes the same key in its `package { … }` call, and `overrides.<name>.license.set =
"MIT"` sets or corrects it from outside.

`prefix = "/usr"` configures a fixed install prefix in autotools, Meson, CMake and make. They install
through `DESTDIR` and copy that prefix's subtree to the package output. `meson.defs.prefix` and
`cmake.defs.CMAKE_INSTALL_PREFIX` override the common field; configure and install use the same
value. `/` also works. The builders make pkg-config prefixes relative in `lib`, `share` and
multiarch directories. Use these fields, not raw prefix flags: configure's prefix flags and an
autotools `prefix=` in `makeFlags` or `installFlags` are rejected, so install cannot silently use
a different prefix. make takes the prefix as `PREFIX=` and `prefix=` and passes `--prefix` to a
hand-written configure; with a declared prefix, raw ones in `make.flags`, `make.installFlags` or
`make.configureFlags` are rejected. Prefixes must be absolute and contain no `..`
components. An unexpected staged file outside that prefix is an error. `stagedRoots` names the
other roots a package keeps or drops: `stagedRoots = { "/etc" = "share/factory/etc"; "/var" =
null; }` copies the staged `/etc` to that output directory and drops `/var`, a nested root
(`"/etc/ssh"`) before its parent.

Lock files need no translation. For Cargo, Go, npm, pnpm, Yarn, Bundler, Deno, Hex, Hackage and
LuaRocks, the lock file in the source is turned into fixed-output fetches at build time, by a
dynamic derivation, with the hashes the lock file already has. Where it has none (Go, Hackage,
LuaRocks) they are kept in `locks/*.toml`.

If a package needs something between or instead of those, `phases` edits the build system's
list: `before.<phase>`, `after.<phase>`, `replace.<phase>` take a phase or a list, `remove` a
list. A phase is one of a build system's or a piece of nu with a name. Inside the nu, `$c` holds
the paths and facts of the build (`$c.out`, `$c.src`, `$c.build`, `$c.njobs`, `$c.platform`):

```nix
phases.after."autotools.install" = { name = "sh-alias"; run = ''^ln -s bash $"($c.out)/bin/sh"''; };
phases.replace."autotools.configure" = "perl.configure";
phases.remove = [ "cargo.test" ];
```

`phases = [ … ]` spells the whole list out instead. With several build systems the edits apply
to the first one's list.

Phases too long to keep inline can live in their own file: a phase `"rust.configure"` whose
prefix is no build system is `rust.nu` next to package.nix. pkgs/ru/rust does this.

Every build ends the same way. ELF outputs are made relocatable. `bin/<name> --version` runs in
an empty environment and has to print the pinned version as a whole: `1.2` is not found in
`11.2`, `1.20` or `1.2.3`, so the recipe's version is the one the program prints. A `dlopen`
that finds nothing during that run fails the build, unless `tests.dlopen = [ "libudev.so.1" ]`
declares it optional. The run is repeated from a copy of the closure under another root.
`tests.separate = true` puts the test phase in its own derivation.

Hardening and `-O2 -g` are compiler defaults, injected by the driver and not through `CFLAGS`.
`cc.hardening.fortify = false` turns one off, `cc.cflags = [ "-DFOO" ]` (and `cxxflags`,
`ldflags`) adds to every compile regardless of build system. Debug info lands in a separate
`debug` output by build-id (`nix-build -A curl.debug`, then
`gdb -iex "set debug-file-directory ./result-debug/lib/debug"`).

Choices a user may want to make differently are `features`. The package declares them with a
default and reads the chosen values back:

```nix
{ package, pkgs, features, on }:
package {
  name = "curl";
  features = {
    tls = { values = [ "openssl" "gnutls" "none" ]; default = "openssl"; doc = "TLS backend"; };
    http3 = { default = false; };
  };
  dependencies = on (features.tls != "none") [ pkgs.${features.tls} ] ++ on features.http3 [ pkgs.ngtcp2 ];
  cmake.defs.USE_NGTCP2 = features.http3;
}
```

A feature has the type of its default. `values` lists what a string, or each element of a list,
may be. To choose:
`import ./. { features.tls = "gnutls"; }` sets it for every package that declares `tls`,
`overrides.curl.features.http3 = true` for curl alone. `repkgs info curl` lists a package's
features and their current values.

A few fields are rarer. `prebuilt = true` takes an upstream binary and only makes it
relocatable. `install."bin/deno" = "deno"` copies files with no phases at all.
`completions.bash = [ "completions/foo.bash" ]` (and `zsh`, `fish`, `nu`) installs shell
completions to their standard directories (`nu` to nushell's vendor autoload).
`exports.propagate = [ pkgs.pcre2 ]` is for a library whose users must also see another, a
`Requires:` line in its .pc file. `exports = false` marks toolchains and applications that
nothing links against.

## Keeping it current

`uptrack` (pkgs/up/uptrack, also `repkgs update …`) reads every `sources.toml`, asks upstream
for new versions, and rewrites pin and hash:

```console
$ uptrack check          # what is outdated
$ uptrack apply zlib     # bump, prefetch, update the hash (--commit: one commit per bump)
$ uptrack lock fzf       # refresh locks/go.toml from its go.sum
```

More in [docs/uptrack.md](docs/uptrack.md).

## Pull requests

The title is `<scope>: <what>`: lower case, no period, 72 characters at most. With one commit it
is the commit subject. `<scope>` is a package name or a part of the tree (`builder`, `uptrack`,
`treefmt`, `lints`, `seed`, `nix`).

| Type          | Title                                | Example                              |
| ------------- | ------------------------------------ | ------------------------------------ |
| Update        | `<name>: <old> -> <new>`             | `fd: 10.5.0 -> 10.5.2`               |
| New package   | `<name>: new package at <version>`   | `hyperfine: new package at 1.20.0`   |
| Fix or change | `<scope>: <effect>`                  | `sqlite: pass -soname only on linux` |
| Batch         | `updates: <group>, <count> packages` | `updates: core, 15 packages`         |

The description has the parts of [.github/pull_request_template.md](.github/pull_request_template.md),
in that order:

- **Summary**: one or two sentences, what changes and why.
- **Impact**: how many derivations of `nix/checks.nix` change, which platforms, and the risk.
- **Tested**: what was built and run, and what was not. "Not built" is a correct answer, a
  missing line is not.
- **Notes**: optional.

nixbot checks the title and the description with the effect `pr-format` ([nix/effects.nix](nix/effects.nix),
[tools/pr-format.nu](tools/pr-format.nu)) when the build of a pull request is green. To try a text
before that: `nu tools/pr-format.nu '<title>' <file with the description>`.

The rebuild count is the number of derivations that differ from `main`:

```console
$ nix-instantiate nix/checks.nix | sort > new
$ git stash; nix-instantiate nix/checks.nix | sort > old; git stash pop
$ comm -23 new old | wc -l
```

An update that changes most of the set goes into a batch with the others of its kind: one pull
request, one commit and one table row for each package. Each of them alone would rebuild
everything again.

## Repository layout

```
pkgs/xx/<name>/   the packages, xx being the first two letters. Some hold more than
                  package.nix: bootstrap.nu (a toolchain recipe), src/ (in-tree programs), patches
bootstrap/        seed → stage0 (musl cc) → stage1 (llvm) → stage2 (cc, one per platform)
nix/              evaluation. package.nix turns a spec into a derivation, build-systems.nix
                  defines each `uses` entry, fetch.nix the lock-file fetchers
builder/          build time. prepare, finish, and one nu module per build system
locks/            hashes that lock files lack (go.sum, hackage, luarocks)
tests/builder/    tiny packages per language that check what builder/ does to them (`repkgs test`)
docs/             design.md (why), uptrack.md, plan.md
tools/repkgs/     the cli (its README.md is for changing it)
```

Four in-tree programs hold this together. **jig** (pkgs/ji/jig, C++) is what `cc` and `rustc`
resolve to inside a build: compiler driver, cache client and ELF fixup in one binary. **jigd**
(pkgs/ji/jigd, Go) is the per-machine daemon behind the socket, holding the cache and the build
slots. **launch** and **crt-interp** are the few hundred bytes that let scripts and ELF binaries
run from any path. **uptrack** (nu) does the updates.

## How the bootstrap goes

```
seed        static nu, clang, lld, bsdtar, toybox, make …
→ stage0    musl + libc++ + jig: a C/C++ compiler for the build machine
→ stage1    glibc + libc++, cmake, then clang + lld for all targets: the set's compiler
→ stage2    compiler-rt + libc + libc++: cc-<platform>, one per target, built by that clang
→ pkgs/*
→ rust, go, zig, ghc, jdk: the upstream binary as <lang>-bootstrap, then built from source
```

The seed itself is reproducible from `pkgs/se/seed/build.nix`.

## License

MIT, see [LICENSE](LICENSE). Patches under `pkgs/` carry the license of the project they apply to.
