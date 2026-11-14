# CONFIG_SITE for every autoconf configure (builder/prepare.nu, bootstrap/run.nu). Answers that are
# facts of our platforms (Linux >= 5.10 glibc or musl, macOS >= 14, clang/lld, LP64 little endian), not of any
# package: mostly AC_RUN_IFELSE probes, which cannot run when cross compiling and would otherwise
# fall back to pessimistic guesses (gnulib then builds replacement functions). Package-specific
# probe results are cached separately per (script, toolchain, deps) by jig, see builder/core.nu.
# configure sources this as sh. $host is always set (autotools.nu passes --host even
# natively); the fallbacks cover scripts sourcing this without it.
# One file in parts, <NN>-<scope>.sh: nix/config-site.nix joins those for the host's and the build
# machine's OS, so a windows-only answer does not rebuild linux. Each keeps its own `if` guard.

# builder/systems/autotools.nu: build paths kept out of configure's recorded argv
test "$prefix" = NONE && prefix=${PKGS_PREFIX:-NONE}
test "$cache_file" = /dev/null && cache_file=${PKGS_CONFIG_CACHE:-/dev/null}
# our layout has no sbin/ (finish.nu layout-check)
test "$sbindir" = '${exec_prefix}/sbin' && sbindir='${exec_prefix}/bin'

case "${host:-$(uname -m)}" in
  x86_64*) site_cpu=x86_64 ;;
  aarch64*) site_cpu=aarch64 ;;
  riscv64*) site_cpu=riscv64 ;;
  loongarch64*) site_cpu=loongarch64 ;;
  powerpc64le* | ppc64le*) site_cpu=powerpc64le ;;
  *) site_cpu=unknown ;;
esac
case "${host:-linux}" in
  *windows* | *mingw*) site_os=windows ;;
  *darwin*) site_os=macos ;;
  *musl*) site_os=linux site_libc=musl ;;
  *) site_os=linux site_libc=${site_libc:-glibc} ;; # bootstrap/default.nix sets it for stage0's native musl
esac

