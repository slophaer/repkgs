# Go from source, bootstrapped with go-bootstrap. cgo goes through our cc
{
  package,
  buildPkgs,
  sources,
}:
package {
  name = "go";
  source = sources.default;
  buildDependencies = [ buildPkgs.go-bootstrap ];
  phases = [
    {
      name = "build";
      luau = ''
        local cross = b.platform.cross
        env.GOROOT_BOOTSTRAP = dirname(tool("go")) .. "/.."
        env.GOROOT_FINAL = b.out
        env.GOCACHE = `{b.build}/go-cache`
        env.GOFLAGS = "-trimpath"
        -- a GNU build-id for finish.nu's debug split
        env.GO_LDFLAGS = "-B gobuildid"
        if b.cache then
          env.GOCACHEPROG = tool("gocacheprog")
        end
        -- cross: make.bash builds the toolchain twice, the target's lands in bin/<os>_<arch>/
        -- and pkg/tool/<os>_<arch>/, cgo parts through cc (the target's) and cc-build
        env.CC = if cross then env.CC_FOR_BUILD else "cc"
        if cross then
          env.CC_FOR_TARGET = "cc"
        end
        env.GOOS = b.platform.osNames.go
        env.GOARCH = b.platform.names.go
        run(cmd("sh", "make.bash"), { cwd = "src" })
        -- pkg/obj and the bootstrap dist tool are build leftovers
        try_remove("pkg/obj")
        try_remove("pkg/bootstrap")
        if cross then
          local target = `{env.GOOS}_{env.GOARCH}`
          for _, kind in { "bin", "pkg/tool" } do
            for _, path in { files(kind .. "/*"), files(kind .. "/*", "dir") } do
              for _, p in path do
                if basename(p) ~= target then
                  remove(p)
                end
              end
            end
          end
          for _, p in files(`bin/{target}/*`) do
            move(p, "bin")
          end
          remove(`bin/{target}`)
        end
        mkdir(b.out)
        for _, d in { "bin", "pkg", "src", "lib", "misc", "go.env", "VERSION" } do
          copy(d, b.out)
        end
        -- testdata: 40MB nothing at runtime reads
        for _, d in files(b.out .. "/src/**/testdata", "dir") do
          try_remove(d)
        end
      '';
    }
  ];
  bin = [
    "go"
    "gofmt"
  ];
  tests.version = "version";
  exports = false;
}
