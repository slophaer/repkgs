# An output names no store directory: exports.json writes `propagate` as `{store}/<hash>-<name>`,
# and finish writes a dependency in a .pc or .cmake file relative to the file. An image copies the
# closure into another store directory (Golconda: /usr/nix/store), and the text keeps its meaning
use checks.nu *

let store = ($env.pkg | path dirname)
let e = (open $"($env.pkg)/exports.json")
let c_root = ($e.propagate | first | str replace "{store}" $store)
let c_name = ($c_root | path basename)
assert "exports.json names no store directory" (not (open --raw $"($env.pkg)/exports.json" | str contains $"($store)/"))
assert "propagate keeps the hash, so the reference" ($e.propagate == [$"{store}/($c_name)"])
assert "propagate names C" ($c_name | str ends-with "-test-propagate-c")

# each file names C's lib relative to its own directory, and that directory exists
for f in [[file var]; [lib/pkgconfig/store-text.pc pcfiledir] [lib/cmake/store-text/store-text-config.cmake CMAKE_CURRENT_LIST_DIR]] {
  let path = $"($env.pkg)/($f.file)"
  let text = (open --raw $path)
  assert $"($f.file) names no store directory" (not ($text | str contains $"($store)/"))
  let lib = ($text | parse -r $"\\$\\{($f.var)\\}\(?<rest>[^ \";]*/($c_name)/lib)" | get -o rest.0 | default "")
  assert $"($f.file) names C relative to itself: ($text)" ($lib != "")
  let resolved = ($path | path dirname | path join ($lib | str trim --left --char "/") | path expand)
  assert $"($f.file) reaches C's lib: ($resolved)" ($resolved == $"($c_root)/lib")
}
done
