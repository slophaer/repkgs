{
  package,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "ncurses";
  uses = [ "autotools" ];
  # default terminfo dir relative to libtinfo. A terminfo entry cannot name a file relative to
  # itself, so the few with init files keep upstream's /usr/share/tabset
  patches = [ ./relocatable.patch ];
  # cross: the terminfo database is compiled by a tic that runs on the build machine
  buildDependencies = on platform.cross [ buildPkgs.ncurses ];
  # widec with the classic names as linker scripts, libtinfo split out (what ghc bindists NEED),
  # terminfo searched relative to nothing store-bound: $TERMINFO_DIRS and the usual system paths
  autotools.flags = [
    "--with-shared"
    "--without-debug"
    "--without-ada"
    "--enable-widec"
    "--with-versioned-syms"
    "--enable-pc-files"
    "--disable-stripping"
    "--with-terminfo-dirs=/etc/terminfo:/lib/terminfo:/usr/share/terminfo"
    "--with-manpage-format=normal"
  ]
  # the win32 terminal driver cannot live in a separate libtinfo
  ++ on (platform.os != "windows") [ "--with-termlib" ]
  ++ on (platform.os == "windows") [
    "--enable-term-driver"
    "--enable-sp-funcs"
  ]
  ++ on platform.cross [
    "--with-tic-path=${buildPkgs.ncurses}/bin/tic"
    "--with-infocmp-path=${buildPkgs.ncurses}/bin/infocmp"
  ];
  phases.before."autotools.configure" = {
    name = "environment";
    luau = ''
      -- configure derives the .pc dir from pkg-config's search path otherwise
      env.PKG_CONFIG_LIBDIR = `{b.out}/lib/pkgconfig`
      env.BUILD_CC = env.CC_FOR_BUILD -- cross: it guesses gcc
    '';
  };
  phases.after."autotools.install" = [
    {
      name = "compat-links";
      luau = ''
        local lib = `{b.out}/lib`
        local names = { "ncurses", "form", "panel", "menu" }
        if b.platform.os ~= "windows" then
          table.insert(names, "tinfo")
        end
        -- -lncurses, -ltinfo etc. resolve to the wide variants
        for _, l in names do
          link(linklib(l .. "w"), `{lib}/{linklib(l)}`)
          if b.platform.binfmt ~= "coff" then
            link(shlib(l .. "w", "6"), `{lib}/{shlib(l, "6")}`)
          end
          link(`{l}w.pc`, `{lib}/pkgconfig/{l}.pc`)
        end
        -- a #!$SHELL script duplicating the .pc files
        remove(`{b.out}/bin/ncursesw6-config`)
      '';
    }
  ];
  tests.run = false; # interactive
  bin = [
    "tic"
    "tput"
    "infocmp"
  ];
  tests.version = "-V";
}
