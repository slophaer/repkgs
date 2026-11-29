# .symtab (and DWARF, where the build made any) of a linked file in the `debug` output under its
# path, a .gnu_debuglink to it in the file. An object keeps .symtab for the linker, loses its DWARF
use checks.nu *

def sections [f: string]: nothing -> string { ^llvm-readelf -S -W $f }

for c in [[out debug file]; [$env.libc $env.libcDebug lib/libc.so.6] [$env.libc $env.libcDebug lib/libunwind.so.1.0] [$env.runtimes $env.runtimesDebug lib/libc++.so.1.0]] {
  assert $"($c.out | path basename) has a debug output" ($c.debug != "")
  let s = (sections $"($c.out)/($c.file)")
  assert $"($c.file): no DWARF" (not ($s | str contains " .debug_"))
  assert $"($c.file): no .symtab" (not ($s | str contains " .symtab "))
  assert $"($c.file): a .gnu_debuglink" ($s | str contains " .gnu_debuglink ")
  assert $"($c.file).debug: .symtab" (sections $"($c.debug)/lib/debug/($c.file).debug" | str contains " .symtab ")
}
# the runtimes compile without -g, glibc with it
assert "libc.so.6.debug: DWARF" (sections $"($env.libcDebug)/lib/debug/lib/libc.so.6.debug" | str contains " .debug_info ")
let crt = (sections $"($env.libc)/lib/crt1.o")
assert "crt1.o: no DWARF, .symtab kept" ((not ($crt | str contains " .debug_")) and ($crt | str contains " .symtab "))
done
