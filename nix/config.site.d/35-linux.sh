if test "$site_libc" = glibc; then
# glibc >= 2.39 declares these as asm redirects to the _np symbols: AC_CHECK_FUNCS' link test
# fails, and gnulib's fallback then compiles to _np calling itself
ac_cv_func_posix_spawn_file_actions_addchdir=yes
ac_cv_func_posix_spawn_file_actions_addfchdir=yes
fi

