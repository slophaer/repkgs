# The `debug` output's shared part. Splitting DWARF off is per format: binfmt/elf (by build-id),
# binfmt/macho (.dSYM by UUID)
use core.nu *

# objcopy fails on archives with non-object members (LTO bitcode, lib.rmeta): those keep DWARF
export def strip-archives [out: path, archives: table]: nothing -> nothing {
  if ($archives | is-empty) { return }
  ^chmod u+w ...$archives.path
  for f in $archives {
    if (^llvm-objcopy --strip-debug $f.path | complete).exit_code != 0 { note debug $"DWARF left in ($f.rel)" }
  }
}
