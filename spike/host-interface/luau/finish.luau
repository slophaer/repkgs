--!strict
-- Port of builder/finish.nu for ELF, against the host interface (types.luau). Not ported: Mach-O and
-- COFF, `prebuilt = true` (implant.nu), tests.separate, the summary of jig's log.
local debug = require("./debug")
local exports = require("./exports")
local launchers = require("./launchers")
local types = require("./types")
local util = require("./util")

type Host = types.Host
type Build = types.Build
type Entry = types.Entry

local function exists(h: Host, p: string): boolean
	return h.stat(p, true) ~= nil
end

local function regular(h: Host, dir: string, depth: number?): { Entry }
	return util.filter(h.walk(dir, depth), function(e)
		return e.kind == "file"
	end)
end

local function paths(entries: { Entry }): { string }
	return util.map(entries, function(e)
		return e.path
	end)
end

-- spec.install {"<dest under $out>": glob | [globs]} and spec.links {"<path>": "<target>"}
local function install_map(h: Host, b: Build)
	local install, links = b.spec.install, b.spec.links
	if install then
		for _, dest in h.json.keys(install) do
			local from = install[dest]
			local globs = if type(from) == "string" then { from } else from
			local to = b.out .. "/" .. dest
			local found = {}
			for _, g in globs do
				util.extend(found, h.files(g))
			end
			if #found == 0 then
				error(`install {dest}: nothing matches {table.concat(globs, " ")}`)
			end
			h.mkdir(if util.ends(dest, "/") or #found > 1 then to else util.dirname(to))
			for _, f in found do
				h.copy(f, to)
			end
		end
	end
	if links then
		for path, target in links do
			h.mkdir(util.dirname(b.out .. "/" .. path))
			h.link(target, b.out .. "/" .. path)
		end
	end
end

local function bins(h: Host, b: Build, root: string): { string }
	return b.spec.bin or if exists(h, `{root}/bin/{b.spec.name}`) then { b.spec.name } else {}
end

-- docs, and junk with absolute paths or timestamps. Gives the files that are left
local function prune(h: Host, b: Build): { Entry }
	for _, d in { "share/doc", "share/info", "share/gtk-doc" } do
		h.remove(b.out .. "/" .. d)
	end
	for _, e in regular(h, b.out) do
		local junk = util.ends(e.rel, ".la")
			or util.ends(e.rel, "/perllocal.pod")
			or util.ends(e.rel, "/.packlist")
			or e.rel == "lib/charset.alias"
		if junk then
			h.remove(e.path)
		elseif util.starts(e.rel, "share/man/") and util.ends(e.rel, ".gz") then
			h.run(h.cmd("gzip", "-d", e.path))
		elseif string.match(e.rel, "%.[pg]ch$") then
			error("precompiled headers in output do not relocate: " .. e.rel)
		end
	end
	return regular(h, b.out)
end

-- installed copies of source scripts have the path of the build's interpreter, from prepare. The
-- original of each is in the ledger under the hash of what prepare wrote
local function undo_shebangs(h: Host, b: Build)
	local ledger = b.top .. "/shebangs"
	if not exists(h, ledger) then
		return
	end
	local small = util.filter(regular(h, b.out), function(e)
		return e.size <= 1023 * 1024
	end)
	for _, f in h.search(paths(small), nil, "^#! ?/nix/store/") do
		local orig = `{ledger}/{h.hash_file(f)}`
		if exists(h, orig) then
			h.write(f, h.read(orig))
		end
	end
end

local function relocate(h: Host, b: Build, files: { Entry })
	if b.platform.binfmt ~= "elf" or b.spec.prebuilt == true then
		error("not in this spike: " .. b.platform.binfmt .. ", prebuilt")
	end
	if b.spec.debug then
		debug.split(h, b, files)
	end
	launchers(h, b)
	local deny = {}
	if b.platform.cross then
		for _, d in b.build_dependencies do
			if not table.find(b.dependencies, d) then
				util.extend(deny, { "--deny", d })
			end
		end
	end
	if b.spec.prebuilt ~= "ldso" then
		h.run(h.cmd("reloc-fixup", b.out, "--dest", b.dest, table.unpack(deny)))
	end
end

-- the prefix as `<var>/../..`, relative to the file that names it
local function relative_text(h: Host, b: Build, files: { Entry }, suffix: string, var: string)
	local ours = util.filter(files, function(f)
		return util.ends(f.rel, suffix)
	end)
	for _, f in h.search(paths(ours), b.out) do
		local depth = #string.split(string.sub(f, #b.out + 2), "/") - 1
		local up = table.concat(table.create(depth, ".."), "/")
		h.write(f, util.replace(h.read(f), b.out, "${" .. var .. "}/" .. up))
	end
end

-- foo-config and other sh scripts: the prefix from $0
local function relative_scripts(h: Host, b: Build)
	if not exists(h, b.out .. "/bin") then
		return
	end
	local function own(line: string): boolean
		local bare = string.gsub(line, "[\"']", "")
		return bare == "prefix=" .. b.out
	end
	for _, f in h.search(paths(regular(h, b.out .. "/bin", 1)), b.out) do
		local text = string.gsub(h.read(f), "\n$", "")
		local lines = string.split(text, "\n")
		if not string.match(lines[1], "^#!.*sh$") or #util.filter(lines, own) == 0 then
			continue
		end
		local new = util.map(lines, function(l)
			if own(l) then
				return 'prefix=$(cd "$(dirname "$0")/.." && pwd -P)'
			end
			return util.replace(l, b.out, "${prefix}")
		end)
		h.write(f, table.concat(new, "\n"))
		h.log("script", `bin/{util.basename(f)}: prefix from $0`)
	end
end

-- absolute links become relative to their place in the store, none may dangle
local function relative_links(h: Host, b: Build)
	for _, l in h.walk(b.out) do
		if l.kind ~= "link" then
			continue
		end
		local at = b.dest .. "/" .. l.rel
		local target: string
		if util.starts(l.target, b.out .. "/") then
			target = b.dest .. string.sub(l.target, #b.out + 1)
		elseif util.starts(l.target, "/") then
			target = util.normal(l.target)
		else
			target = util.normal(util.dirname(at) .. "/" .. l.target)
		end
		if not util.starts(target, b.store .. "/") then
			error(`symlink {l.rel} -> {l.target} leaves the store`)
		end
		if util.starts(l.target, "/") then
			h.link(util.relative_link(at, target), l.path)
		end
		local inside = util.starts(target, b.dest .. "/")
		if not h.stat(if inside then b.out .. string.sub(target, #b.dest + 1) else target) then
			error(`symlink {l.rel} -> {l.target} dangles`)
		end
	end
end

-- prefix -> store. What still names the prefix is an error
local function to_store(h: Host, b: Build, files: { Entry })
	h.set_mode({ b.out }, "u+rwX", true)
	relative_text(h, b, files, ".pc", "pcfiledir")
	relative_text(h, b, files, ".cmake", "CMAKE_CURRENT_LIST_DIR")
	local man = util.filter(files, function(f)
		return util.starts(f.rel, "share/man/")
	end)
	for _, f in h.search(paths(man), b.out) do
		h.write(f, util.replace(h.read(f), b.out, "/usr"))
		h.log("man", util.basename(f) .. " named the prefix, now /usr")
	end
	relative_scripts(h, b)
	relative_links(h, b)
	local left = h.search(paths(regular(h, b.out)), b.out)
	if #left > 0 then
		local names = {}
		for i = 1, math.min(10, #left) do
			names[i] = string.sub(left[i], #b.out + 2)
		end
		error(`not relocatable: {#left} files name the install prefix: {table.concat(names, ", ")}`)
	end
	h.move(b.out, b.dest)
end

-- the program prints its version, in place and from a copy of the closure under another root
local function version_check(h: Host, b: Build)
	local tests = b.spec.tests
	local ours = bins(h, b, b.dest)
	local line: (boolean | string)? = if tests then tests.version else nil
	if line == nil then
		line = #ours > 0
	end
	if line == false or b.platform.cross and not b.tests_run then
		return
	end
	local words = if type(line) == "string" then string.split(line, " ") else { "--version" }
	if not table.find(ours, words[1]) then
		table.insert(words, 1, ours[1])
	end
	local shown = table.concat(words, " ")
	local want = string.gsub(b.spec.version, "%-r%d+$", "")
	local audit_out = b.top .. "/dlaudit.txt"
	local optional = tests and tests.dlopen or {}

	local function check(root: string)
		h.remove(audit_out)
		local argv = { "-i", "HOME=" .. b.top }
		if b.platform.dlaudit ~= "" then
			table.insert(argv, "LD_AUDIT=" .. b.platform.dlaudit)
			table.insert(argv, "DLAUDIT_OUT=" .. audit_out)
			table.insert(argv, "GLIBC_TUNABLES=glibc.rtld.optional_static_tls=0x10000")
		end
		table.insert(argv, `{root}/bin/{words[1]}`)
		table.move(words, 2, #words, #argv + 1, argv)
		local r = h.try_run(h.cmd("env", table.unpack(argv)), { cwd = "/" })
		if r.code ~= 0 or not string.find(r.out .. r.err, want, 1, true) then
			error(`version check: "{shown}" did not print {want} (exit {r.code})\n{r.out}{r.err}`)
		end
		if exists(h, audit_out) then
			for l in string.gmatch(h.read(audit_out), "[^\n]+") do
				if not table.find(optional, l) then
					error(`version check: dlopens {l}, not in the closure`)
				end
			end
		end
	end

	check(b.dest)
	local root = b.top .. "/relocated"
	h.mkdir(root)
	local roots = table.clone(b.roots)
	table.insert(roots, util.dirname(b.platform.launch, 2))
	for _, d in util.unique(roots) do
		h.link(d, root .. "/" .. util.basename(d))
	end
	h.copy(b.dest, root)
	check(root .. "/" .. util.basename(b.dest))
	h.remove(root)
	h.log("version", `{shown} -> {want}`)
end

return function(h: Host, b: Build)
	install_map(h, b)
	if not exists(h, b.out) then
		error("nothing was installed into $out")
	end
	for _, n in bins(h, b, b.out) do
		if not exists(h, `{b.out}/bin/{n}`) then
			error(`bin/{n} missing in output`)
		end
	end
	h.set_mode({ b.out }, "u+rwX", true)
	local files = prune(h, b)
	for _, d in { "lib64", "sbin" } do
		if exists(h, b.out .. "/" .. d) then
			error(d .. "/ in output: install into lib/ and bin/")
		end
	end
	undo_shebangs(h, b)
	h.mkdir(b.outputs.debug)
	relocate(h, b, files)
	exports.write(h, b)
	to_store(h, b, files)
	version_check(h, b)
end
