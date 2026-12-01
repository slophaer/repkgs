# libcap builds libcap.so and libpsx.so as plain libraries. Its run-able form copies the
# interpreter of a probe program into .interp: an absolute store path of glibc that no relocation
# rewrites in a library, and that names the store in an image that copies the closure elsewhere
use checks.nu *

let store = ($env.pkg | path dirname)
for name in [libcap.so libpsx.so] {
  let file = ($"($env.pkg)/lib/($name)" | path expand)
  let headers = (^llvm-readelf --program-headers --wide $file)
  assert $"($name) has no interpreter" (not ($headers | str contains "INTERP"))
  assert $"($name) names no store directory" ((open --raw $file | into binary | bytes index-of ($"($store)/" | into binary)) == -1)
}
done
