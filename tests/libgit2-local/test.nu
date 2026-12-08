# libgit2-local reads and writes repositories on the disk. It links no libssh2 and no libssl, and
# its pkg-config file requires none of them. `nu` links libgit2-local, so it loads neither
use checks.nu *

# the library names that an ELF file lists as needed, without the directory part
def needed [file: path]: nothing -> list<string> {
  ^llvm-readelf --dynamic ($file | path expand) | parse -r 'Shared library: \[(?<name>[^\]]+)\]' | get name | path basename
}

def refuses [what: string, names: list<string>] {
  assert $"($what) names libpcre2 or libgit2: ($names)" ($names | any { $in =~ '^lib(pcre2|git2)' })
  for forbidden in [libssh2 libssl libcrypto] {
    let found = ($names | where { $in | str starts-with $forbidden })
    assert $"($what) links no ($forbidden): ($found)" ($found | is-empty)
  }
}

refuses "libgit2.so" (needed $"($env.pkg)/lib/libgit2.so")
let requires = (open --raw $"($env.pkg)/lib/pkgconfig/libgit2.pc" | lines | where { $in | str starts-with "Requires" } | str join " ")
assert $"libgit2.pc requires no ssh or tls: ($requires)" (not ($requires =~ 'libssh2|openssl|libssl|libcrypto'))
# a package with launchers keeps its program as `.nu`, one without keeps it as `nu`
let program = ([.nu nu] | each { $"($env.nushell)/bin/($in)" } | where { $in | path exists } | first)
refuses "nu" (needed $program)
done
