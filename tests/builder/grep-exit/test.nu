# grep exits 1 for "no match" and 2 for an error. A check that reads only its output takes the
# error for "nothing found" and passes
use core.nu *
use finish.nu
use checks.nu *

let dir = (mktemp -d)
$env.NIX_BUILD_TOP = (mktemp -d)
"names /the/prefix" | save $"($dir)/hit"
"names nothing" | save $"($dir)/miss"
assert "hit" ((grep-files "-rlF" /the/prefix $dir) == [$"($dir)/hit"])
assert "no match is an empty list" ((grep-files "-rlF" /elsewhere $dir) == [])
fails "an error stops" { grep-files "-rlF" /the/prefix $"($dir)/absent" }

# prepare: a script grep cannot read
let src = (mktemp -d)
"#!/usr/bin/env sh\n" | save $"($src)/script"
^chmod 100 $"($src)/script"
fails "fix-shebangs stops" { fix-shebangs $src }

# finish: sudo-like modes (0111) hid a file from the check for the install prefix
let out = (mktemp -d)
mkdir $"($out)/share"
$"root=($out)" | save $"($out)/share/secret"
^chmod 111 $"($out)/share/secret"
$env.PKGS_CTX = {spec: {}}
let msg = (try { finish to-store $out $out []; "" } catch {|e| $e.msg })
assert $"unreadable file is checked: ($msg)" ($msg =~ "not relocatable: 1 files")
done
