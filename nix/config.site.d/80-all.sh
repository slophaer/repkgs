# per cpu: long double format, unaligned access, what -march in nix/platforms.nix guarantees
case "$site_cpu" in
  x86_64)
    ac_cv_sizeof_long_double=16          # x87 80-bit in 16 bytes
    ac_cv_type_long_double_wider=yes
    gl_cv_cc_long_double_expbit0='word 2 bit 0'
    ac_cv_unaligned_access=yes
    ax_cv_have_sse2_ext=yes ax_cv_have_sse3_ext=yes ax_cv_have_ssse3_ext=yes ax_cv_have_sse41_ext=yes
    ax_cv_have_sse42_ext=yes ax_cv_have_avx_ext=yes ax_cv_have_avx2_ext=yes   # x86-64-v3
    ;;
  aarch64)
    ac_cv_sizeof_long_double=16          # IEEE binary128
    ac_cv_type_long_double_wider=yes
    gl_cv_cc_long_double_expbit0='word 3 bit 16'
    ac_cv_unaligned_access=yes
    ;;
  riscv64)
    ac_cv_sizeof_long_double=16          # IEEE binary128 (soft)
    ac_cv_type_long_double_wider=yes
    gl_cv_cc_long_double_expbit0='word 3 bit 16'
    ac_cv_unaligned_access=no            # legal but may trap to firmware emulation: treat as no
    ;;
  loongarch64)
    ac_cv_sizeof_long_double=16          # IEEE binary128 (soft)
    ac_cv_type_long_double_wider=yes
    gl_cv_cc_long_double_expbit0='word 3 bit 16'
    ac_cv_unaligned_access=yes           # LA464 handles it in hardware
    ;;
  powerpc64le)
    ac_cv_sizeof_long_double=16          # IEEE binary128 (--with-long-double-format=ieee, POWER9 hw)
    ac_cv_type_long_double_wider=yes
    gl_cv_cc_long_double_expbit0='word 3 bit 16'
    ac_cv_unaligned_access=yes
    ;;
esac
# clang's <float.h> has no C23 *_IS_IEC_60559 and gnulib's probe does not look for them, so its
# own tests fail to compile. Have gnulib generate its replacement header
gl_cv_header_float_h_isoc23=no
# all of them: little endian IEEE double/float
gl_cv_cc_double_expbit0='word 1 bit 20'
gl_cv_cc_float_expbit0='word 0 bit 23'
unset site_cpu site_os
