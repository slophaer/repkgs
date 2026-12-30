# luau-host (host.cpp) and luau-analyze, both from the source of Luau, with our own clang
{ package }:
package {
  name = "luau-host";
  phases = [
    {
      name = "build";
      run = ''
        x make $"-j($c.njobs)" config=release CXX=c++ build/release/luau-analyze build/release/libluauvm.a build/release/libluaucompiler.a build/release/libluaubytecode.a build/release/libluauast.a build/release/libluaucommon.a
        let libs = ([compiler bytecode ast vm common] | each { $"build/release/libluau($in).a" })
        mkdir $"($c.out)/bin"
        x c++ -std=c++17 -O2 -Wall -Wextra -IVM/include -ICompiler/include -ICommon/include ${./host.cpp} ...$libs -pthread -o $"($c.out)/bin/luau-host"
        cp build/release/luau-analyze $"($c.out)/bin/"
      '';
    }
  ];
  bin = [
    "luau-host"
    "luau-analyze"
  ];
  tests.version = false;
}
