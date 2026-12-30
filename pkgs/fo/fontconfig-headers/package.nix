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
      luau = ''
        local meson = read("meson.build")
        local function number(name: string): string
          return match(meson, `\n{name} = (%d+)\n`)
        end
        if number("cachesnapversion") ~= "0" then
          error("fontconfig: a snapshot, set NEXT_CACHE_VERSION")
        end
        local header = read("fontconfig/fontconfig.h.in")
        header = replace(header, "@CACHE_VERSION@", number("cacheversion"))
        header = replace(header, "@CACHE_MIN_COMPAT_VERSION@", number("cachemincompat"))
        header = replace(header, "@CACHE_SNAP_VERSION@", "0")
        header = replace(header, "@NEXT_CACHE_VERSION@", "0")
        if string.find(header, "@[A-Z_]+@") then
          error("fontconfig.h.in: a value is not filled")
        end
        write("fontconfig/fontconfig.h", header)
      '';
    }
  ];
  install."include/fontconfig/" = "fontconfig/{fontconfig,fcfreetype,fcprivate}.h";
}
