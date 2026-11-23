# Writes mkShell's $out/setup (nix/mk-shell.nix): what a build of the shell's packages would see,
# from their exports.json (builder/exports.nu). The search paths and cc flags follow
# builder/env.nu (`toolchain`, `package-cc`), without its build defaults; it is not imported, as
# a change there rebuilds every package. Inputs, from the derivation: packages, baseTools,
# toolchain (empty for mkShellNoCC)
use exports.nu [dep-closure dep-dirs exports-of]

let words = {|v| $v | split row " " | compact -e }
let packages = (do $words $env.packages)
let toolchain = (do $words $env.toolchain)
# the packages and everything they propagate (a .pc's Requires), as a build's dependencies
let deps = (dep-closure $packages)

# 'v', for sh
let quote = {|v| $"'($v | str replace -a "'" "'\\''")'" }
# VAR VALUES: the values, then what VAR held if anything. Nothing for no values: an empty entry
# in PATH is the working directory
let prepend = {|var, values|
  if ($values | is-empty) { null } else { $"export ($var)=(do $quote ($values | str join ':'))\"${($var):+:$($var)}\"" }
}
let bins = {|roots| $roots | where { $"($in)/bin" | path exists } | each { $"($in)/bin" } }

# exports.env of the packages themselves, as builder/launchers.nu gives a program its
# dependencies' (cacert: SSL_CERT_FILE)
let exported = ($packages | each {|p| exports-of $p | get env } | reduce -f {} {|it, acc| $acc | merge $it })
# jig's cc reads $PKGS_CC at run time, keyed by the toolchain's root: the dependency dirs as
# -isystem and trailing -L, which also become the output's RUNPATH
let cc = ($toolchain | each {|t|
  let root = ($"($t)/bin/cc" | path expand | path dirname -n 2)
  let flags = {
    cflags: (dep-dirs $deps includeDirs | each { $"-isystem($in)" })
    cxxflags: []
    ldflags: (dep-dirs $deps libDirs | each { $"-L($in)" })
  }
  $"export PKGS_CC=(do $quote ({$root: $flags} | to json -r))"
})

let lines = [
  # nix develop sources it in the build sandbox, where PATH is a placeholder
  'if [ "${PATH:-}" = /path-not-set ]; then unset PATH; fi'
  (do $prepend PATH ((do $bins ($packages ++ $toolchain)) ++ (do $bins (do $words $env.baseTools))))
  (do $prepend PKG_CONFIG_PATH (dep-dirs $deps pkgconfigDirs))
  (do $prepend ACLOCAL_PATH (dep-dirs $deps aclocalDirs))
  (do $prepend CMAKE_PREFIX_PATH ($deps | get root))
  ...($exported | items {|k, v| $"export ($k)=(do $quote $v)" })
  ...$cc
  # nix-shell runs shellHook through `runHook shellHook`, only when setup defines it
  'runHook() { eval "eval \"\${$1:-}\""; }'
]
mkdir $env.out
$lines | compact | str join "\n" | save $"($env.out)/setup"
