--!strict
-- Everything before the first phase: environment, platform detection and the source tree, either unpacked and
-- patched or restored for a tests derivation
local core = require "./core"
local env = require "./env"
local exports = require "./exports"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

type Build = types.Build
type Path = types.Path

local QEMU_LA57, QEMU_4_LEVELS = "0x1000000000000", "0x400000000000"

-- The *_FOR_BUILD convention of AX_PROG_CC_FOR_BUILD and glib: a compiler for the build machine without target
-- flags, and a pkg-config that finds nothing instead of target libraries. meson.luau reads these variables too.
-- cc-rs and pkg-config-rs want the same as <VAR>_<build triple>
local function build_machine_tools(b: Build): { [string]: string }
	if not b.platform.cross then
		return {
			CC_FOR_BUILD = "cc",
			CXX_FOR_BUILD = "c++",
			CPP_FOR_BUILD = "cc -E",
			PKG_CONFIG_FOR_BUILD = "pkg-config",
		}
	end
	local dir = b.top / "for-build"
	local nothing = (dir / "no-pc"):mkdir()
	local pkg_config = dir / "pkg-config"
	pkg_config:write(`#!/bin/sh\nPKG_CONFIG_PATH= PKG_CONFIG_LIBDIR={nothing} exec pkg-config "$@"\n`)
	pkg_config:make_executable()
	local rust = strings.gsub(b.platform.buildRustTriple, "-", "_")
	return {
		CC_FOR_BUILD = "cc-build",
		CXX_FOR_BUILD = "c++-build",
		CPP_FOR_BUILD = "cc-build -E",
		PKG_CONFIG_FOR_BUILD = pkg_config.text,
		CFLAGS_FOR_BUILD = "",
		CXXFLAGS_FOR_BUILD = "",
		CPPFLAGS_FOR_BUILD = "",
		LDFLAGS_FOR_BUILD = "",
		[`CC_{rust}`] = "cc-build",
		[`CXX_{rust}`] = "c++-build",
		[`PKG_CONFIG_{rust}`] = pkg_config.text,
	}
end

-- When cross compiling, checks whether binfmt_misc on this machine runs target binaries. `probe` is the
-- target's ld.so. Without binfmt, build systems that support an emulator get one
local function resolve_platform(b: Build, probe: string)
	local p = b.platform
	if p.cross then
		p.transparent = b.try({ probe, "--version" }).code == 0
		if p.transparent then
			p.emulator = {}
		end
		b.log("platform", `{p.name} binfmt={p.transparent}`)
	end
	env.put(b, build_machine_tools(b))
	b.env.PKGS_EMULATOR = table.concat(p.emulator, " ")
	-- qemu-user may place guest mappings above 2^48, for example for V8's code range. A real arm64 process has
	-- no addresses there, and PAC keeps its signature in those bits, so return addresses fail to authenticate.
	-- binfmt-registered qemu reads this variable too.
	-- The reservation must also fit the host. With 4-level paging user space ends at 2^47, and reserving 2^48
	-- fails with "Unable to find a guest_base to satisfy all guest address mapping requirements". So use 2^48
	-- only with 5-level paging (la57) and 2^46 elsewhere
	if p.cross then
		local cpuinfo = b.path "/proc/cpuinfo"
		local la57 = cpuinfo:exists() and cpuinfo:read():find "%sla57%s" ~= nil
		b.env.QEMU_RESERVED_VA = if la57 then QEMU_LA57 else QEMU_4_LEVELS
	end
	if p.os == "windows" then
		b.env.WINEPREFIX = `{b.top}/wine`
		b.env.WINEDEBUG = "-all,err+module"
		b.env.WINEDLLOVERRIDES = "mscoree,mshtml="
	end
end

-- Sources arrive unpacked (nix/sources.nix)
local function unpack_source(b: Build, from: string, patches: { string }, source: Path)
	b.log("unpack", from)
	b.path(from):real():copy(source)
	-- -F0 rejects hunks whose context does not match, instead of applying them somewhere similar
	for _, p in patches do
		b.log("patch", p)
		b.run { "patch -p1 -F0 -i ?", p, cwd = source }
	end
	core.fix_shebangs(b, source)
end

-- Restores the tree to the same absolute path, because configured files contain it
local function restore(b: Build, tree: string)
	b.log("restore", tree)
	for _, d in { "source", "build" } do
		(b.path(tree) / d):copy(b.top / d)
	end
end

-- Cross tests need binfmt: libtool wrappers, meson runners and ctest's execute_process all run target binaries
-- where no emulator can be inserted
local function can_test(b: Build): boolean
	if b.spec.tests and b.spec.tests.run == false then
		return false
	end
	local runs = not b.platform.cross or b.platform.transparent
	if not runs then
		b.log("untested", `{b.platform.name}: no binfmt on this builder`)
	end
	return runs
end

-- `tree` is the tree kept by tests.separate, for a tests derivation. `keep` reuses the source directory if it
-- has files
export type Options = { tree: string?, keep: boolean? }

-- `a` holds the derivation's attributes
return function(b: Build, a: any, systems: { [string]: core.System }, options: Options)
	local from_tree = options.tree
	b.store = b.path(b.env.NIX_STORE)
	b.top = b.path(b.env.NIX_BUILD_TOP)
	b.spec = a.spec
	for name, system in systems do
		b.spec[name] = core.merge_options(b, name, system.options, b.spec[name])
	end
	-- Builds install outside the store, and finish.luau moves the result there (docs/design.md, Relocatable
	-- outputs). In a tests derivation b.out is the built package, and our own output only gets a marker file
	b.out = if from_tree then b.path(a.package) else b.top / "prefix"
	b.dest = b.path(a.outputs.out)
	if a.outputs.debug then
		b.debug = b.path(a.outputs.debug)
	end
	b.env.PKGS_RESULT = a.outputs.out
	-- Nix uses 0 for all cores
	local cores = tonumber(b.env.NIX_BUILD_CORES or "0") :: number
	if cores > 0 then
		b.njobs = cores
	end
	b.dependencies = lists.map(a.dependencies, b.path)
	b.build_dependencies = lists.map(a.buildDependencies, b.path)
	b.deps = exports.closure(b, b.dependencies)
	b.template = function(text)
		return exports.template(text, b.out, b.store)
	end

	local p = table.clone(a.platform)
	p.transparent = false
	p.sysroot = b.path(p.sysroot)
	p.relocStub = b.path(p.relocStub)
	for _, field in { "interp", "launch", "dlaudit" } do
		p[field] = if p[field] ~= "" then b.path(p[field]) else nil
	end
	b.platform = p

	env.load(b, a.CONFIG_SITE)
	resolve_platform(b, a.platform.probe)
	b.roots = lists.map(b.env.JIG_STORE_ROOTS:split " ", b.path)
	-- JIG_SOCK is only set outside the sandbox, by `repkgs dev`. jig reads it itself
	b.cache = b.env.JIG_SOCK ~= nil or (b.store.parent / "var/nix/jigd/socket"):exists()
	if b.cache then
		env.put(b, env.compiler_caches(b))
	end

	local source = (b.top / "source"):mkdir()
	b.build = (b.top / "build"):mkdir()
	if from_tree then
		restore(b, from_tree)
	elseif not (options.keep and #source:children() > 0) then
		unpack_source(b, a.src, a.patches, source)
	end
	b.src = source / (b.spec.root or ".")
	assert(b.src:exists(), `root: no {b.spec.root or "."} in the source`)
	b.cwd = b.src
	b.tests_run = from_tree ~= nil or can_test(b)
end
