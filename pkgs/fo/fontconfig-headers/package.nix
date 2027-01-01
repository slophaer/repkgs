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
        local meson = (b.cwd / "meson.build"):read()
        local function number(name: string): string
          local value = string.match(meson, `\n{name} = (%d+)\n`)
          return assert(value, `meson.build has no {name}`)
        end
        assert(number("cachesnapversion") == "0", "fontconfig: a snapshot, set NEXT_CACHE_VERSION")
        local header = (b.cwd / "fontconfig/fontconfig.h.in"):read()
        header = strings.replace(header, "@CACHE_VERSION@", number("cacheversion"))
        header = strings.replace(header, "@CACHE_MIN_COMPAT_VERSION@", number("cachemincompat"))
        header = strings.replace(header, "@CACHE_SNAP_VERSION@", "0")
        header = strings.replace(header, "@NEXT_CACHE_VERSION@", "0")
        local left = string.match(header, "@[A-Z_]+@")
        assert(not left, `fontconfig.h.in: {left or ""} is not filled`);
        (b.cwd / "fontconfig/fontconfig.h"):write(header)
      '';
    }
  ];
  install."include/fontconfig/" = "fontconfig/{fontconfig,fcfreetype,fcprivate}.h";
}
