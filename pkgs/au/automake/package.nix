{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "automake";
  uses = [ "autotools" ];
  # aclocal and automake find their modules and macros relative to themselves
  patches = [ ./relocatable.patch ];
  buildDependencies = [
    buildPkgs.autoconf
    buildPkgs.perl
  ];
  dependencies = [
    pkgs.autoconf
    pkgs.perl
  ];
  tests.run = false;
}
