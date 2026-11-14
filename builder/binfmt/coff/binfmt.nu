# PE's part of finish (relocate, before reloc-fixup): launchers through pe.nu. No debug output
# yet, but CodeView LF_BUILDINFO in static libraries names the compiler's store path.
# See binfmt/elf/binfmt.nu for how finish.nu finds it.
use ../../core.nu *
use ../../debug.nu [strip-archives]
use ../../pe.nu
use ../../runtime-env.nu

export def main [c: record, inv: table]: nothing -> nothing {
  strip-archives $c.out ($inv | where type == f and rel =~ '\.(lib|obj|a)$')
  pe $c (runtime-env (attrs).dependencies (runtime-env sys-libs $c) $c.out)
}
