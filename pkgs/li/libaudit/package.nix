{ package }:
package {
  name = "libaudit";
  uses = [ "autotools" ];
  license = "LGPL-2.1-or-later"; # COPYING.LIB; each file of lib/ and common/ says "version 2.1 ... or any later version"
  # only the library, with the helper library `common` that it links in. auditd, the tools and
  # the plugins (GPL-2.0-or-later) are neither built nor installed
  autotools.flags = [
    "--without-python3"
    "--without-golang"
    "--disable-zos-remote" # an audisp plugin that wants LDAP
  ];
  autotools.buildTarget = [
    "-C"
    "common"
  ];
  phases.after."autotools.build" = [
    {
      name = "build-lib";
      run = "x make $\"-j($c.njobs)\" -C lib";
    }
  ];
  autotools.testTarget = [
    "-C"
    "lib"
    "check"
  ];
  autotools.installTarget = [
    "-C"
    "lib"
    "install"
  ];
  platforms.os = [ "linux" ];
}
