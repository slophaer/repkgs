# Everything after the last phase, in the order `main` lists it.
use core.nu *
use debug.nu [split-debug split-debug-macho strip-archives]
use exports.nu [dep-closure exports-of]
use implant.nu
use launchers.nu

# --env: the cd must outlive the call
export def --env main [
  --keep-tree  # tests.separate: save source+build tree for the tests derivation
]: nothing -> nothing {
  let c = (ctx)
  install-map $c
  if $keep_tree { save-tree (attrs).outputs.tree }
  if not ($c.out | path exists) { error make {msg: "nothing was installed into $out"} }
  for b in (bins $c) {
    if not ($"($c.out)/bin/($b)($c.platform.ext.exe)" | path exists) { error make {msg: $"bin/($b)($c.platform.ext.exe) missing in output"} }
  }
  ^chmod -R u+rwX $c.out # what follows reads every file, and some install -m 0111 (sudo)
  let inv = (prune $c.out (inventory $c.out))
  layout-check $c.out
  # installed copies of source scripts carry the build env's path from prepare: not a dependency
  fix-shebangs $c.out $c.njobs --undo
  mkdir (attrs).outputs.debug
  relocate $c $inv
  write-exports $c.out $c.spec $c.platform $c.deps
  note exports (open --raw $"($c.out)/exports.json" | from json | to json -r)
  cd $env.NIX_BUILD_TOP
  to-store $c.out $c.dest $inv
  version-check ($c | update out $c.dest)
  cache-summary
}

# Rewrite the absolute prefix in `files` as `<var>/../..`, i.e. relative to the file itself:
# ${pcfiledir} for .pc files, ${CMAKE_CURRENT_LIST_DIR} for autoconf-substituted FooConfig.cmake
# (fftw), which is what cmake-generated ones use
def relativize-text [prefix: string, var: string, files: list<string>]: nothing -> nothing {
  if ($files | is-empty) { return }
  for f in (grep-files "-lF" $prefix ...$files) {
    let up = ($f | path dirname | path relative-to $prefix | path split | each { ".." } | str join "/")
    let text = (open --raw $f | str replace -a $prefix $"${($var)}/($up)")
    $text | save -f $f
  }
}

# The same for the store paths of the dependencies (libssh2.pc: -L/nix/store/<hash>-openssl/lib):
# `<var>/../../..` is the store directory. The hash stays in the text, so the reference stays. An
# image copies the closure into another store directory, and the files keep their meaning there
def relativize-store [prefix: string, var: string, files: list<string>]: nothing -> nothing {
  if ($files | is-empty) { return }
  let store = $"($env.NIX_STORE)/"
  for f in (^grep -lF $store ...$files | complete | get stdout | lines) {
    let up = ($f | path dirname | path relative-to $prefix | path split | each { ".." } | append ".." | str join "/")
    let text = (open --raw $f | str replace -a $store $"${($var)}/($up)/")
    $text | save -f $f
  }
}

# documentation quoting the configured prefix has no relative form
def generic-man-prefix [prefix: string, pages: list<string>]: nothing -> nothing {
  if ($pages | is-empty) { return }
  let hits = (grep-files "-lF" $prefix ...$pages)
  for f in $hits {
    let text = (open --raw $f | str replace -a $prefix "/usr")
    $text | save -f $f
  }
  if ($hits | is-not-empty) { note man $"($hits | length) pages named the prefix, now /usr" }
}

# foo-config style sh scripts: prefix from $0
def relativize-scripts [prefix: string]: nothing -> nothing {
  # listed afresh: launchers renamed bin/x to bin/.x
  let scripts = (if ($"($prefix)/bin" | path exists) { ^find $"($prefix)/bin" -maxdepth 1 -type f | collect | lines } else { [] })
  if ($scripts | is-empty) { return }
  const FROM_0 = 'prefix=$(cd "$(dirname "$0")/.." && pwd -P)'
  for f in (grep-files "-lF" $prefix ...$scripts) {
    let lines = (open --raw $f | lines)
    if ($lines.0 !~ '^#!.*sh$') or not ($lines | any { ($in | str replace -ar `["']` "") == $"prefix=($prefix)" }) { continue }
    ($lines
      | each {|l| if ($l | str replace -ar `["']` "") == $"prefix=($prefix)" { $FROM_0 } else { $l | str replace -a $prefix '${prefix}' } }
      | str join "\n" | save -f $f)
    note script $"bin/($f | path basename): prefix from $0"
  }
}


# prefix -> store, anything still naming the prefix is an error (a declared spec.prefix may remain)
export def to-store [prefix: string, dest: string, inv: table]: nothing -> nothing {
  ^chmod -R u+rwX $prefix # some install -m 0444, or 0111 (sudo), which the checks could not read
  relativize-text $prefix pcfiledir ($inv | where type == f and rel =~ '\.pc$' | get path)
  relativize-text $prefix CMAKE_CURRENT_LIST_DIR ($inv | where type == f and rel =~ '\.cmake$' | get path)
  relativize-store $prefix pcfiledir ($inv | where type == f and rel =~ '\.pc$' | get path)
  relativize-store $prefix CMAKE_CURRENT_LIST_DIR ($inv | where type == f and rel =~ '\.cmake$' | get path)
  generic-man-prefix $prefix ($inv | where type == f and rel starts-with share/man/ | get path)
  relativize-scripts $prefix
  relativize-links $prefix $dest
  # a package with spec.prefix may name that prefix in its files: whoever installs it there serves
  # them from that path. The scratch prefix is still rejected
  let declared_prefix = (ctx).spec.prefix?
  let hits = (grep-files "-rlF" $prefix $prefix)
  if ($hits | is-not-empty) {
    let detail = ($hits | first 10 | each {|f|
      let found = (^strings -n ($prefix | str length) $f | collect | lines | where { $in | str contains $prefix } | uniq | first 3
        | each { str replace -a $prefix '$out' | str substring 0..120 })
      $"  ($f | path relative-to $prefix): ($found | str join ', ')"
    })
    let more = if ($hits | length) > 10 { $"
  ... and (($hits | length) - 10) more" } else { "" }
    error make {msg: $"not relocatable: ($hits | length) files name the install prefix \(shown as $out). Make the path relative to the file \(reloc.h RELOC, ${pcfiledir}, $ORIGIN) or configure it away:
($detail | str join "
")($more)"}
  }
  # files may name the declared prefix (e.g. /usr/lib/systemd): allowed, reported
  if ($declared_prefix | is-not-empty) {
    let declared_hits = (^grep -rlF $declared_prefix $prefix | complete | get stdout | lines)
    if ($declared_hits | is-not-empty) {
      note declared-prefix $"($declared_hits | length) files contain the declared prefix ($declared_prefix)"
    }
  }
  # a Windows store (and tar on a runner) holds no symlinks: openssl's 5600 man aliases become copies
  if (ctx).platform.os == "windows" { ^cp -rL $prefix $dest; ^rm -rf $prefix } else { ^mv $prefix $dest }
}

# tests derivation output: a result marker. The package itself is untouched
export def tests []: nothing -> nothing {
  mkdir $env.PKGS_RESULT
  {package: (ctx).out, passed: true} | to json | save $"($env.PKGS_RESULT)/result.json"
  note tests passed
}

# spec.install {"<dest under $out>": glob | [globs]} relative to the source tree, a dest ending
# in / is a directory. spec.links {"<path>": "<target>"}, bin/ entries get the platform's exe suffix
def install-map [c: record]: nothing -> nothing {
  for e in ($c.spec.install? | default {} | transpose dest from) {
    let to = $"($c.out)/($e.dest)"
    let from = ($e.from | each {|g| files --any $g } | flatten)
    if ($from | is-empty) { error make {msg: $"install ($e.dest): nothing matches ($e.from)"} }
    if ($e.dest | str ends-with "/") or ($from | length) > 1 {
      mkdir $to
      for f in $from { ^cp -rp $f $to }
    } else {
      mkdir ($to | path dirname)
      ^cp -rp $from.0 $to
    }
  }
  for e in ($c.spec.links? | default {} | transpose path target) {
    let exe = (if ($e.path | str starts-with "bin/") { $c.platform.ext.exe } else { "" })
    mkdir ($"($c.out)/($e.path)" | path dirname)
    ^ln -sfn $"($e.target)($exe)" $"($c.out)/($e.path)($exe)"
  }
}

# source and build tree as a plain directory: the store and binary caches compress and dedup
# files, a tarball would defeat both. The store sets every mtime to 1, and with all of them
# equal make has nothing to rebuild
def save-tree [tree: path]: nothing -> nothing {
  mkdir $tree
  cd $env.NIX_BUILD_TOP
  x cp -a source build $tree
}

# `bin`, defaulting to the package's name when bin/<name> got installed
def bins [c: record]: nothing -> list<string> {
  $c.spec.bin? | default (if ($"($c.out)/bin/($c.spec.name)($c.platform.ext.exe)" | path exists) { [$c.spec.name] } else { [] })
}

# the tree walked once, later steps filter it (toybox find has no %y)
export def inventory [out: path]: nothing -> table {
  let n = (($out | str length) + 1)
  [f l d] | each {|t|
    ^find $out -mindepth 1 -type $t -printf '%s\t%p\t%l\n' | collect | from tsv --noheaders --no-infer
    | rename size path target | insert type $t
  } | flatten | update size { into int } | insert rel { $in.path | str substring $n.. }
}

# docs, junk with absolute paths or timestamps. Returns the inventory minus what it removed.
# x.dSYM is what `clang -g a.c -o x` leaves on Darwin. split-debug-macho makes its own
export def prune [out: path, inv: table]: nothing -> table {
  let dirs = ([share/doc share/info share/gtk-doc] ++ ($inv | where type == d and rel =~ '\.dSYM$' | get rel))
  for d in $dirs { rm -rf $"($out)/($d)" }
  let inv = ($inv | where {|e| not ($dirs | any {|d| $e.rel == $d or ($e.rel | str starts-with $"($d)/") }) })
  let files = ($inv | where type == f)
  let junk = ($files | where { $in.rel =~ '(\.la|/perllocal\.pod|/\.packlist|^lib/charset\.alias)$' })
  if ($junk | is-not-empty) { rm ...$junk.path }
  let gz = ($files | where rel =~ '^share/man/.*\.gz$')
  if ($gz | is-not-empty) { x gzip -d ...$gz.path }
  let pch = ($files | where rel =~ '\.[pg]ch$')
  if ($pch | is-not-empty) { error make {msg: $"precompiled headers in output do not relocate: ($pch.rel | first 3 | str join ' ')"} }
  $inv | where rel not-in $junk.rel | update rel {|e| if $e.rel in $gz.rel { $e.rel | str replace -r '\.gz$' "" } else { $e.rel } } | update path {|e| $"($out)/($e.rel)" }
}

# lib/ and bin/ only
export def layout-check [out: path]: nothing -> nothing {
  for d in [lib64 sbin] {
    if ($"($out)/($d)" | path exists) { error make {msg: $"($d)/ in output: configure with --libdir/--sbindir so it installs into lib/ and bin/"} }
  }
}

# absolute links become relative to their place in the store, none may dangle
def relativize-links [prefix: string, dest: string]: nothing -> nothing {
  # listed afresh: launchers added links
  for l in (^find $prefix -type l -printf '%P\t%l\n' | collect | from tsv --noheaders --no-infer | rename rel target) {
    # where it points once the tree is at dest
    let target = (if ($l.target | str starts-with $"($prefix)/") { $"($dest)/($l.target | path relative-to $prefix)" } else { $"($dest)/($l.rel)" | path dirname | path join $l.target | path expand -n })
    if not ($target | str starts-with $"($env.NIX_STORE)/") { error make {msg: $"symlink ($l.rel) -> ($l.target) leaves the store"} }
    if ($l.target | str starts-with "/") { ^ln -sfn (relative-link $"($dest)/($l.rel)" $target) $"($prefix)/($l.rel)" }
    let here = (if ($target | str starts-with $"($dest)/") { $"($prefix)/($target | path relative-to $dest)" } else { $target })
    if not ($here | path exists -n) { error make {msg: $"symlink ($l.rel) -> ($l.target) dangles"} }
  }
}

# link at `from` pointing to `to`, both absolute: the relative target
def relative-link [from: string, to: string]: nothing -> string {
  let f = ($from | path split | drop 1 | skip 1)
  let t = ($to | path split | skip 1)
  let common = ($f | zip $t | take while { $in.0 == $in.1 } | length)
  $f | skip $common | each { ".." } | append ($t | skip $common) | path join
}

# sonames named in an ELF file's .note.dlopen (systemd's ELF_NOTE_DLOPEN: notes of owner "FDO",
# type 0x407c0c0a, each a JSON array of {feature, soname: [...]}). Not ELF or no such section: []
def dlopen-sonames [path: string]: nothing -> list<string> {
  let dump = (^llvm-objdump -j .note.dlopen -s $path | complete)
  if $dump.exit_code != 0 { return [] }
  # " 03b8 5b7b2266 65617475 7265223a 22626c6b  [{"feature":"blk": address, up to 4 hex words, ASCII
  let hex = ($dump.stdout | lines | parse -r '^ [0-9a-f]+ (?<w>(?:[0-9a-f]{2,8} ?){1,4})' | get w | str replace -a ' ' '' | str join '')
  if ($hex | is-empty) { return [] }
  let b = ($hex | decode hex)
  let u32 = {|o| $b | bytes at $o..<($o + 4) | into int --endian little }
  let pad = {|n| ($n + 3) // 4 * 4 }
  mut o = 0
  mut out = []
  while $o + 12 <= ($b | bytes length) {
    let namesz = (do $u32 $o)
    let descsz = (do $u32 ($o + 4))
    let name = ($b | bytes at ($o + 12)..<($o + 12 + $namesz) | decode utf-8 | str trim -c (char nul))
    let d = $o + 12 + (do $pad $namesz)
    if $name == "FDO" and (do $u32 ($o + 8)) == 0x407c0c0a {
      let json = ($b | bytes at $d..<($d + $descsz) | decode utf-8 | str trim -c (char nul) | from json)
      $out ++= ($json | each { $in.soname? | default [] } | flatten)
    }
    $o = $d + (do $pad $descsz)
  }
  $out | uniq
}

# dlopen(3) of a bare soname searches the RUNPATH of the object that calls it (and no ld.so.cache
# or LD_LIBRARY_PATH may be available). The builder puts the dirs there: jig's link adds the
# dependency dir of each soname its objects name in .note.dlopen, reloc-fixup keeps a dir of the
# package's own that the file names (pkgs/ji/jig/src/dlopen_note.h). Checked after reloc-fixup:
# every soname a file names in .note.dlopen that a dependency or the package's own lib/ has must
# be in a dir of its final RUNPATH, else the build fails; one neither has is optional (a note).
# What the link cannot see (a one-step compile and link, LTO bitcode, -Wl,@file) needs -rpath
export def dlopen-check [c: record, inv: table]: nothing -> nothing {
  let exports = (if $c.spec.exports? == false { {} } else { $c.spec.exports? | default {} })
  let own = ((["lib"] ++ ($exports.libDirs? | default [])) | uniq | each { $"($c.out)/($in)" })
  let libdirs = ((dep-closure ($c.deps | get root) | each {|d| $d.libDirs | each {|l| $"($d.root)/($l)" } } | flatten)
    ++ $own | where { $in | path exists })
  # a RUNPATH entry of a file at `rel` as a directory here: $ORIGIN counts from dest, own dirs map back to out
  let resolve = {|rel, entry|
    let abs = ($entry | str replace -r '^\$ORIGIN' ($"($c.dest)/($rel)" | path dirname))
    let parts = ($abs | path split | reduce -f [] {|p, acc| if $p == ".." { $acc | drop 1 } else if $p == "." { $acc } else { $acc | append $p } })
    let dir = ($parts | path join)
    if ($dir | str starts-with $"($c.dest)/") or $dir == $c.dest { $dir | str replace $c.dest $c.out } else { $dir }
  }
  mut bad = []
  for e in ($inv | where type == f) {
    let sonames = (dlopen-sonames $e.path)
    if ($sonames | is-empty) { continue }
    let rp = (^llvm-readelf -d $e.path | parse -r 'Library runpath: \[(?<r>[^\]]*)\]' | get -o r.0 | default "")
    let dirs = ($rp | split row ":" | where { $in != "" } | each {|x| do $resolve $e.rel $x })
    for s in $sonames {
      let have = ($libdirs | any {|l| $"($l)/($s)" | path exists })
      let found = ($dirs | any {|d| $"($d)/($s)" | path exists })
      if $have and not $found { $bad ++= [$"($e.rel): ($s)"] }
      if not $have { note dlopen $"($e.rel): ($s) is in no dependency or the package's own lib/" }
    }
  }
  if ($bad | is-not-empty) {
    error make {msg: $".note.dlopen names libraries a dependency or the package's own lib/ has, but RUNPATH does not reach them \(the link saw no object that names them, or RUNPATH had no room: pass -Wl,-rpath,<dir>\):\n($bad | str join "\n")"}
  }
}

# What the binaries of each format need before reloc-fixup. prebuilt `true` implants interp +
# stub, "ldso" stays byte-identical behind a launcher
def binaries-elf [c: record, inv: table]: nothing -> nothing {
  if $c.spec.debug { split-debug $c.out (attrs).outputs.debug $c.njobs ($inv | where type == f) }
  if $c.spec.prebuilt? == true { implant $c }
  launchers $c
}

def binaries-macho [c: record, inv: table]: nothing -> nothing {
  if $c.spec.debug { split-debug-macho $c.out (attrs).outputs.debug $c.njobs ($inv | where type == f) }
}

# no debug output yet, but CodeView LF_BUILDINFO in static libraries names the compiler's store path
def binaries-coff [c: record, inv: table]: nothing -> nothing {
  strip-archives $c.out ($inv | where type == f and rel =~ '\.(lib|obj|a)$')
  launchers $c
}

# --deny: a cross output must not mention build-machine packages, --sdk: system dylibs must be in it
def relocate [c: record, inv: table]: nothing -> nothing {
  match $c.platform.binfmt {
    "elf" => { binaries-elf $c $inv }
    "macho" => { binaries-macho $c $inv }
    "coff" => { binaries-coff $c $inv }
  }
  let a = (attrs)
  let deny = (if $c.platform.cross { $a.buildDependencies | where { $in not-in $a.dependencies } | each { [--deny $in] } | flatten } else { [] })
  let sdk = (if $c.platform.binfmt == "macho" { [--sdk $c.platform.sysroot] } else { [] })
  if $c.spec.prebuilt? != "ldso" { x reloc-fixup $c.out --dest $c.dest ...$sdk ...$deny }
  # anew: launchers moved bin/x to bin/.x
  if $c.platform.binfmt == "elf" { dlopen-check $c (inventory $c.out) }
}

# `want` in `text` as a whole version: not glued to another one, so 1.2 is not in 11.2, 1.20 or
# 1.2.3 (nor in 0.1.2). The version character before and after is a digit, or a dot with a digit
# on its other side; a letter, "-", "+", a space or a sentence's last dot may touch it (v1.2,
# go1.2, 1.2-rc1, "version 1.2."). The regex crate has no lookaround, so each side lists what may
# touch it, and a failed try consumes nothing: a later whole match still counts
export def version-found [text: string, want: string]: nothing -> bool {
  let w = ($want | str replace -a -r '([\\.+*?()|\[\]{}^$])' '\$1')
  $text =~ ([ '(?m)(?:^|[^0-9.]|[^0-9]\.|^\.)' $w '(?:$|[^0-9.]|\.[^0-9]|\.$)' ] | str join)
}

# tests.version: a command whose output must contain the pinned version as a whole (true =
# --version), its first word picks the binary. Run in place and from a copy of the closure under
# another root (env -i), where an absolute store path would show. Under dlaudit: a failed dlopen
# is an error
def version-check [c: record]: nothing -> nothing {
  let bins = (bins $c)
  let line = ($c.spec.tests?.version? | default ($bins | is-not-empty))
  # qemu-user does not follow launch's execve of the real binary, wine's CreateProcess stays inside
  if $line == false or ($c.platform.cross and not $c.testsRun and ($c.platform.os != "windows" or ($c.platform.emulator | is-empty))) { return }
  let words = (if $line == true { [--version] } else { $line | split row " " })
  let cmd = (if $words.0 in $bins { $words } else { $bins | first 1 | append $words })
  let want = ($c.spec.version | str replace -r '-r[0-9]+$' "")
  let audit_out = $"($env.NIX_BUILD_TOP)/dlaudit.txt"
  # via qemu's -E when emulated. The audit libc needs surplus static TLS (librustc_driver),
  # taken from every thread's stack: 64K, tokio workers have 2M
  let audit = ([$"LD_AUDIT=($c.platform.dlaudit)" $"DLAUDIT_OUT=($audit_out)" "GLIBC_TUNABLES=glibc.rtld.optional_static_tls=0x10000"]
    | where { $c.platform.dlaudit != "" }
    | each {|e| if ($c.platform.emulator | is-empty) { [$e] } else { [-E $e] } } | flatten)
  let run = {|root: string|
    cd /
    rm -f $audit_out
    # empty environment but for HOME (rebar3 crashes without) and the emulator's own.
    # bzip2 --version goes on to compress stdin: stdout can be binary
    let keep = ($env | transpose k v | where k =~ '^(WINE|QEMU_)' | each { $"($in.k)=($in.v)" })
    let r = (^env -i $"HOME=($env.NIX_BUILD_TOP)" ...$keep ...($c.platform.emulator) ...$audit $"($root)/bin/($cmd.0)($c.platform.ext.exe)" ...($cmd | skip 1) | complete)
    let printed = $"($r.stdout)($r.stderr)"
    if $r.exit_code != 0 or not (version-found $printed $want) {
      let part = (if ($printed | str contains $want) { ", found only as a part of another version" } else { "" })
      error make {msg: $"version check: `($cmd | str join ' ')` did not print ($want) \(exit ($r.exit_code)($part))\n($printed)"}
    }
    let missed = (if ($audit_out | path exists) { open --raw $audit_out | lines | uniq | where { $in not-in ($c.spec.tests?.dlopen? | default []) } } else { [] })
    if ($missed | is-not-empty) {
      error make {msg: $"version check: `($cmd | str join ' ')` dlopens ($missed | str join ', '), not in the closure \(a missing dependency, or tests.dlopen = [names] if optional)"}
    }
  }
  do $run $c.out
  # beside the copy: every store root the build saw, launch (bin/ launchers link to it), and the
  # transitive DLL dirs a PE launcher names (an ELF reaches those through the real store)
  let root = $"($env.NIX_BUILD_TOP)/relocated"
  mkdir $root
  let dlls = ((exports-of $c.out).dllDirs | each { path split | take 4 | path join })
  for d in ($c.roots ++ [($c.platform.launch | path dirname -n 2)] ++ $dlls | uniq) { ^ln -sf $d $root }
  ^cp -r $c.out $root
  do $run $"($root)/($c.out | path basename)"
  rm -rf $root
  note version $"($cmd | str join ' ') -> ($want)"
}

# "jig: cc cached=812/855 (95%) compiled=40 …" from $JIG_LOG (tool, outcome, subject, ms per run)
def cache-summary []: nothing -> nothing {
  if not ($env.JIG_LOG | path exists) { return }
  # `query` (cc -v, -dM, -print-*) is not a build step and stays out of the counts
  let runs = (open --raw $env.JIG_LOG | from tsv --noheaders | rename tool outcome subject | where outcome != query)
  let tools = ($runs | group-by tool --to-table)
  let parts = ($tools | each {|t|
    let counts = ($t.items.outcome | uniq -c)
    let total = ($t.items | length)
    let cached = ($counts | where value == cached | get count | append 0 | first)
    let rest = ($counts | where value != cached | each { $"($in.value)=($in.count)" })
    [$t.tool $"cached=($cached)/($total) \(($cached * 100 // $total)%)" ...$rest] | str join " "
  })
  if ($parts | is-not-empty) { note jig ($parts | str join ", ") }
  # only cc subjects say why ("<source> new-key|inputs-changed:<path>|object-gone")
  for t in $tools {
    let reasons = ($t.items | where outcome starts-with compiled and subject =~ " " | get subject | each { split row " " | last })
    if ($reasons | is-empty) { continue }
    note $"($t.tool)-misses" ($reasons | each { split row ":" | first } | uniq -c | each { $"($in.value)=($in.count)" } | str join " ")
    let stale = ($reasons | where $it starts-with "inputs-changed:" | str substring 15.. | uniq -c | sort-by -r count | first 5 | each { $"($in.value) ×($in.count)" })
    if ($stale | is-not-empty) { note $"($t.tool)-stale" ($stale | str join ", ") }
  }
  # a sample of what jig would not cache
  if ($env.JIG_LOG_ARGS | path exists) {
    for l in (open --raw $env.JIG_LOG_ARGS | lines | shuffle | first 5) { note uncached ($l | str substring 0..300) }
  }
}
