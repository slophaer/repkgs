# CONFIG_SITE for one platform: the parts of nix/config.site.d/ for its os and for the build
# machine's (a cross build may configure a helper that runs there), concatenated in file order.
# <NN>-<scope>.sh, scope one of all, posix (anything but windows), linux, macos, windows. Every
# part keeps its own `if test "$site_os"` guard, so leaving parts out changes nothing configure
# sees: it only keeps an edit for one OS from changing the derivations of the others.
{
  # the host's, platform.os
  os,
  # the build machine's, e.g. x86_64-linux
  system,
}:
let
  inherit (builtins)
    any
    attrNames
    concatStringsSep
    elem
    filter
    head
    match
    readDir
    readFile
    ;
  dir = ./config.site.d;
  buildOs = if match ".*-darwin" system != null then "macos" else "linux";
  oses = [
    os
    buildOs
  ];
  wanted =
    scope: scope == "all" || (scope == "posix" && any (o: o != "windows") oses) || elem scope oses;
  scopeOf =
    n:
    let
      m = match "[0-9]+-([a-z]+)\\.sh" n;
    in
    if
      m == null
      || !elem (head m) [
        "all"
        "posix"
        "linux"
        "macos"
        "windows"
      ]
    then
      throw "nix/config.site.d/${n}: not <NN>-<all|posix|linux|macos|windows>.sh"
    else
      head m;
  # attrNames sorts, so NN orders the parts
  parts = filter (n: wanted (scopeOf n)) (attrNames (readDir dir));
in
builtins.toFile "config.site" (concatStringsSep "" (map (n: readFile (dir + "/${n}")) parts))
