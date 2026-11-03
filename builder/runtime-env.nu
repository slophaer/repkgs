# The env part of a package's launch records, shared by the ELF launchers (launchers.nu) and the PE
# ones (pe.nu): a module of its own so that neither format's code is in the other's builder tree.
use core.nu *

# The same for all of a package's bin/ entries: PATH gets every direct dependency that has a bin/
# (propagated packages are libraries, not runtime tools). Each dependency's `exports.env`,
# including transitively propagated ones, become defaults. Direct deps override propagated values
# for the same key.
export def main [deps: list<string>, out: string]: nothing -> record {
  # env: follow propagate transitively. Propagated packages merge first, then the direct
  # dependencies in their declared order, so a direct dependency wins over a propagated one and
  # the order among direct dependencies stays what it was before propagate was followed.
  let closure = (dep-closure $deps)
  let propagated = ($closure | where root not-in $deps)
  let direct = ($deps | each {|d| $closure | where root == $d | first })
  let exported = ($propagated ++ $direct | each {|d| $d.env } | reduce -f {} {|it, acc| $acc | merge $it }
    | items {|k, v| [$k {default: (storerel $v $out)}] } | into record)
  # PATH: direct deps only, not propagated (propagate is for libraries, not bin/ tools)
  let path = ($deps | where { $"($in)/bin" | path exists } | each {|d| storerel $"($d)/bin" $out })
  (if ($path | is-empty) { {} } else { {PATH: {prepend: $path}} }) | merge $exported
}
