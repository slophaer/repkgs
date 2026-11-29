# A copy of one stage2 output ($env.input) with its ELF files split as finish.nu splits a package:
# the DWARF and .symtab of a program or shared library go to the `debug` output as
# lib/debug/<path>.debug, and the file keeps a .gnu_debuglink to it (no build-id here). Objects
# and archives only lose their DWARF, as packages' do: a linker needs their symbols.
use lib.nu *

# ELF type (REL, DYN, EXEC), whether there is anything to move, and archives as "AR"
def kind [f: path]: nothing -> record<file: string, type: string, symbols: bool> {
  let head = (open --raw $f | first 8)
  if $head == ("!<arch>\n" | into binary) { return {file: $f, type: AR, symbols: false} }
  if ($head | first 4) != 0x[7f 45 4c 46] { return {file: $f, type: none, symbols: false} }
  let text = (^llvm-readelf -h -S -W $f)
  {file: $f, type: ($text | parse -r 'Type:\s+(\w+)' | get 0.capture0)
    symbols: (($text | str contains " .symtab ") or ($text | str contains " .debug_"))}
}

def main []: nothing -> nothing {
  let out = $env.out
  let debug = (open $env.NIX_ATTRS_JSON_FILE).outputs.debug
  x cp -a $env.input $out
  x chmod -R u+w $out
  let kinds = (files --no-symlink $"($out)/**/*" | par-each --threads (cores) { kind $in } | sort-by file)
  for f in ($kinds | where type in [AR REL]) { x llvm-objcopy --strip-debug $f.file }
  let linked = ($kinds | where {|f| $f.type in [DYN EXEC] and $f.symbols })
  let targets = ($linked | each {|f| {file: $f.file, dbg: $"($debug)/lib/debug/($f.file | path relative-to $out).debug"} })
  mkdir $debug ...($targets.dbg | path dirname | uniq)
  $targets | par-each --threads (cores) {|t|
    ^llvm-objcopy --only-keep-debug $t.file $t.dbg
    ^llvm-objcopy --strip-unneeded $"--add-gnu-debuglink=($t.dbg)" $t.file
  } | ignore
  note debug $"($targets | length) files split, ($kinds | where type in [AR REL] | length) objects and archives without DWARF"
  x chmod -R go-w $debug
}
