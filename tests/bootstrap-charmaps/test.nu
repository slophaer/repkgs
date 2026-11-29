# The charmaps of glibc are deflate-compressed (3.1 MB for 233 files, 17.7 MB stored by the seed
# gzip), have no timestamp in the header, and each one unpacks.
use checks.nu *

let found = ls ($"($env.libc)/share/i18n/charmaps/*.gz" | into glob)
assert "libc has its charmaps" (($found | length) > 200)
let total = $found | get size | math sum
assert $"the charmaps are deflate, not stored blocks: ($total | into string)" ($total < 5MB)
for f in ($found | get name) {
  let head = open --raw $f | into binary | bytes at 0..<8
  assert $"($f | path basename): gzip magic, method 8, no flags, mtime 0" ($head == 0x[1f8b0800 00000000])
  assert $"($f | path basename): the stream unpacks" ((^gzip -dc $f | complete).exit_code == 0)
}
let utf8 = ^gzip -dc $"($env.libc)/share/i18n/charmaps/UTF-8.gz"
assert "UTF-8.gz unpacks to a charmap" ($utf8 | str contains "CHARMAP")
done
