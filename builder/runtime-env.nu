# The env part of a package's launch records, shared by the ELF launchers (launchers.nu) and the PE
# ones (pe.nu): a module of its own so that neither format's code is in the other's builder tree.
use core.nu *

# The same for all of a package's bin/ entries: PATH gets every dependency that has a bin/, and
# each dependency's `exports.env` become defaults. Empty record when there is nothing to set.
export def main [deps: list<string>, out: string]: nothing -> record {
  let exported = ($deps | each {|d| (exports-of $d).env } | reduce -f {} {|it, acc| $acc | merge $it }
    | items {|k, v| [$k {default: (storerel $v $out)}] } | into record)
  let path = ($deps | where { $"($in)/bin" | path exists } | each {|d| storerel $"($d)/bin" $out })
  (if ($path | is-empty) { {} } else { {PATH: {prepend: $path}} }) | merge $exported
}
