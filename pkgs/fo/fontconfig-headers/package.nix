# The JDK dlopens libfontconfig at run time and only needs its headers to build. Real fontconfig
# (a package of its own once something links it) reads the system's /etc/fonts anyway.
{ package }:
package {
  name = "fontconfig-headers";
  phases = [
    {
      # meson fills fontconfig.h.in from the cache versions in meson.build. Only a snapshot has a
      # next cache version
      name = "fontconfig.h";
      run = ''
        let meson = (open --raw meson.build)
        def number [name: string]: nothing -> string { $meson | parse -r $"\\n($name) = \(?<v>[0-9]+)\\n" | first | get v }
        if (number cachesnapversion) != "0" { error make {msg: "fontconfig: a snapshot, set NEXT_CACHE_VERSION"} }
        let header = (
          open --raw fontconfig/fontconfig.h.in
          | str replace "@CACHE_VERSION@" (number cacheversion)
          | str replace "@CACHE_MIN_COMPAT_VERSION@" (number cachemincompat)
          | str replace "@CACHE_SNAP_VERSION@" "0"
          | str replace "@NEXT_CACHE_VERSION@" "0"
        )
        if $header =~ "@[A-Z_]+@" { error make {msg: "fontconfig.h.in: a value is not filled"} }
        $header | save fontconfig/fontconfig.h
      '';
    }
  ];
  install."include/fontconfig/" = "fontconfig/{fontconfig,fcfreetype,fcprivate}.h";
}
