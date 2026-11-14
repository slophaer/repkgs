if test "$site_os" = macos; then
# libtool greps stderr for this probe and ld64.lld prints a deprecation note: "no" would take the
# ld -r -keep_private_externs path, which lld does not implement
lt_cv_apple_cc_single_mod=yes
fi

