# A package whose exports.json, .pc and .cmake files name a dependency (C) by its store path
{ package, pkgs }:
package {
  name = "test-store-text";
  version = "1";
  source = ./src;
  dependencies = [ pkgs.test-propagate-c ];
  phases = [
    {
      name = "build";
      run = ''
        mkdir $"($c.out)/lib/pkgconfig" $"($c.out)/lib/cmake/store-text"
        let c_root = (dep-root "test-propagate-c" "name C in the development files")
        open --raw store-text.pc | str replace "@C@" $c_root | save $"($c.out)/lib/pkgconfig/store-text.pc"
        open --raw store-text-config.cmake | str replace "@C@" $c_root | save $"($c.out)/lib/cmake/store-text/store-text-config.cmake"
      '';
    }
  ];
  exports.propagate = [ pkgs.test-propagate-c ];
  tests.version = false;
}
