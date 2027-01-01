--!strict
-- Builds glibc with clang and the seed's tools. compiler-rt needs libc headers before libc itself can link
-- against compiler-rt, so `headersOnly` stops after install-headers
local lib = require "../../../bootstrap/lib"
local lists = require "../../../builder/lists"
local strings = require "../../../builder/strings"
local types = require "../../../builder/types"
local w = strings.words

type Path = types.Path

-- Configure arguments per cpu: answers to probes that cannot run when cross compiling, ABI choices, and checks
-- for GCC flags that clang does not need (upstream-ppc64le-clang.patch)
local CPU_FLAGS: { [string]: { string } } = {
	x86_64 = w "--enable-cet libc_cv_have_x86_lahf_sahf=yes libc_cv_have_x86_movbe=yes",
	-- preconfigure reads the cpu from GCC's `.machine` directive, so name it. Fortify is off because clang's
	-- wrapper calls __vasprintf_chk for ieee128, which libc does not have. The mlong_double_128 probe uses a
	-- nested function
	powerpc64le = w [[
		--with-cpu=power9 --enable-fortify-source=no libc_cv_no_gnu_attr_ok=yes libc_cv_mlong_double_128=yes
	]],
}

-- A constant prefix, because lld sorts merged strings by hash and the output must not depend on $out. The path
-- never exists at run time, since glibc-prefix-relative.patch finds data directories from the loaded libc.so.
-- It must differ from the /build/prefix of prepare.luau: libc.a puts this string into every static binary, and
-- finish would report it as a leftover path
local PREFIX = "/build/glibc"

local function patched_source(b: lib.Recipe): Path
	local src = lib.unpack(b, "glibc")
	for _, p in b.attrs.patches do
		b.run { "patch -p1 -i ?", p, cwd = src }
	end
	-- These files use asm constraints that only GCC accepts (an int as "=f", a 128 bit float as "+frm" or
	-- "+dwa"). Without them, glibc uses its generic versions
	if b.attrs.cpu == "loongarch64" then
		local pattern = [["=f" (\(x_cond\|fn_cond\|cls\))]]
		for _, f in strings.lines(b.output { "grep -rl ? sysdeps/loongarch", pattern, cwd = src }) do
			(src / f):remove()
		end
	end
	for _, cpu in { "loongarch", "powerpc" } do
		(src / "sysdeps" / cpu / "fpu/math-barriers.h"):remove()
	end
	return src
end

-- CXX=false, because with a working c++ the build compiles a C++ test helper against our headers. The linker
-- flags are inside no-unused-arguments because configure probes with `-Werror -S`
local function configure(b: lib.Recipe, src: Path, rt: string, sh: Path)
	local a = b.attrs
	-- stylua: ignore
	local cc = table.concat(lists.concat({ "clang" }, lib.target(b), {
		`-resource-dir={rt}`, "--start-no-unused-arguments", "-rtlib=compiler-rt", "-unwindlib=none", "-fuse-ld=lld",
		"--end-no-unused-arguments",
	}), " ")
	local configparms = b.cwd / "configparms"
	configparms:write "with-clang = yes\n" -- checked by Makefiles in sysdeps
	-- stylua: ignore
	b.run {
		"sh", src / "configure", `--prefix={PREFIX}`, "--sysconfdir=/etc", `--host={a.clangTarget}`,
		"--build=x86_64-build-linux-gnu", `--with-headers={a.linuxHeaders}/include`,
		w "--enable-kernel=5.10 --disable-werror --disable-nscd --enable-bind-now --enable-fortify-source",
		"--enable-stack-protector=strong", `libc_cv_slibdir={PREFIX}/lib`, `libc_cv_rtlddir={PREFIX}/lib`,
		CPU_FLAGS[a.cpu] or {},
		env = {
			CONFIG_SHELL = sh, CC = cc, CXX = "false", BUILD_CC = "cc", LDFLAGS = `-L{rt}/lib/{a.clangTarget}`,
			LD = "ld.lld", AR = "llvm-ar", NM = "llvm-nm", OBJCOPY = "llvm-objcopy", OBJDUMP = "llvm-objdump",
			READELF = "llvm-readelf", STRIP = "llvm-strip",
		},
	}
end

-- Moves DESTDIR/PREFIX to the output and removes PREFIX from scripts. Shell scripts (ldd, sotruss,
-- xtrace) get a path relative to themselves. Linker scripts (libc.so, libm.so) get bare names, which the
-- linker looks up beside the script
local function install_tree(dest: Path, out: Path)
	out:mkdir()
	for _, f in (dest / PREFIX:sub(2)):children() do
		f:move(out / f.name)
	end
	for _, f in out:glob "bin/{ldd,sotruss,xtrace}" do
		f:replace(PREFIX, "${0%/*}/..")
	end
	local start = "/* GNU ld script"
	for _, f in out:glob "lib/lib{c,m}.{so,a}" do
		if f:read(#start) == start then
			f:replace(`{PREFIX}/lib/`, "")
		end
	end
end

-- With C.UTF-8 included (about 360 KB), LC_ALL=C.UTF-8 works without a locale package. This runs the localedef
-- that was just built
local function c_utf8_locale(b: lib.Recipe, src: Path)
	local dir = b.out / "lib"
	local locale = (dir / "locale"):mkdir()
	-- stylua: ignore
	b.run {
		dir / b.attrs.interp, "--library-path", dir, b.out / "bin/localedef", "--no-archive", "-i", "C", "-f", "UTF-8",
		locale / "C.utf8",
		env = { I18NPATH = `{src}/localedata` },
	}
end

return function(b: lib.Recipe)
	local a, out = b.attrs, b.out
	local src = patched_source(b)
	-- With headersOnly there is no compiler-rt yet, but the compiler's own resource directory has the headers
	local rt: string = a["compiler-rt"] or b.output "clang --print-resource-dir"
	local sh = b.tool "sh"
	b.cwd = (b.top / "build"):mkdir()
	configure(b, src, rt, sh)

	-- configure derives sysincludes from GCC's directory layout, so set it here. An empty gnulib-extralibdir
	-- avoids about 600 runs of `$(CC) -print-file-name=libgcc_s.so.1`. zonedir is the machine's time zone
	-- database, which is updated separately from libc (glibc-tzdir-etc-zoneinfo.patch)
	local dest = b.top / "dest"
	-- stylua: ignore
	local make = {
		"make", "-j", tostring(b.njobs), `SHELL={sh}`,
		`sysincludes=-nostdinc -isystem {rt}/include -isystem {a.linuxHeaders}/include`,
		"gnulib-extralibdir=", "zonedir=/usr/share/zoneinfo",
	}
	if a.headersOnly then
		b.run { "? install-headers DESTDIR=?", make, dest }
		install_tree(dest, out)
		local stubs = out / "include/gnu/stubs.h"
		if not stubs:exists() then
			stubs:write ""
		end
	else
		b.run { make }
		-- A parallel install races when it renames .dt files to .d
		b.run { "? install -j1 DESTDIR=?", make, dest }
		install_tree(dest, out)
		if a.locale then
			c_utf8_locale(b, src)
		end
	end
	lib.cc_facts(out, { ["include-dirs"] = { "include" } })
end
