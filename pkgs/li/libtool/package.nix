{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "libtool";
  uses = [ "autotools" ];
  # libtoolize finds its aux files and macros relative to itself
  patches = [ ./relocatable.patch ];
  phases.before."autotools.configure" = [
    {
      name = "man-uptodate"; # the patch dates libtoolize.1, and there is no help2man
      run = ''^touch ...(files $"($c.src)/doc/*.1")'';
    }
  ];
  buildDependencies = [ buildPkgs.m4 ];
  # libtool and libtoolize are bash and sh scripts that exec m4
  dependencies = [
    pkgs.m4
    pkgs.bash
  ];
  tests.run = false;
  # its scripts run sed, grep, date… from PATH, which every build has and the check empties
  tests.version = false;
}
