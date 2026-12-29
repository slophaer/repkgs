--!strict
-- Port of what finish needs of builder/exports.nu
local types = require("./types")
local util = require("./util")

type Host = types.Host
type Build = types.Build
type Exports = types.Exports

local exports = {}

local function file(root: string): string
	return root .. "/nix-support/exports.json"
end

function exports.of(h: Host, p: string): Exports
	local e: any = {}
	if h.stat(file(p), true) then
		e = h.json.decode(h.read(file(p)))
	end
	local function expand(s: string): string
		return util.replace(util.replace(s, "{root}", p), "{store}", util.dirname(p))
	end
	local function field(given: any, rels: { string }): { string }
		return given or util.filter(rels, function(d: string)
			return h.stat(p .. "/" .. d, true) ~= nil
		end)
	end
	local name = string.sub(util.basename(p), 34)
	for _, cpu in { "x86_64", "aarch64", "riscv64", "loongarch64", "powerpc64le" } do
		name = string.match(name, "^(.-)%-" .. cpu .. "%-[%w_%-]+$") or name
	end
	local vars = {}
	for _, k in if e.env then h.json.keys(e.env) else {} do
		table.insert(vars, { k, expand(e.env[k]) } :: { any })
	end
	return {
		name = e.name or name,
		includeDirs = field(e.includeDirs, { "include" }),
		libDirs = field(e.libDirs, { "lib" }),
		libs = e.libs or {},
		pkgconfigDirs = field(e.pkgconfigDirs, { "lib/pkgconfig", "share/pkgconfig" }),
		aclocalDirs = field(e.aclocalDirs, { "share/aclocal" }),
		env = h.json.object(vars),
		propagate = e.propagate or {},
		dllDirs = util.map(e.dllDirs or {}, expand),
	}
end

-- the <name> of each library that a program can link
local function linkable(h: Host, b: Build): { string }
	local ext = b.platform.ext.import or b.platform.ext.shared
	local lib = b.out .. "/lib"
	local out = {}
	if h.stat(lib, true) then
		for _, e in h.walk(lib, 1) do
			if util.starts(e.rel, "lib") and util.ends(e.rel, ext) then
				table.insert(out, string.sub(e.rel, 4, -#ext - 1))
			end
		end
	end
	return out
end

-- dependencies that our .pc files and cmake configs name
local function required(h: Host, b: Build, own: Exports): { string }
	local wanted: { [string]: boolean } = {}
	for _, d in own.pkgconfigDirs do
		for _, f in h.files(`{b.out}/{d}/*.pc`) do
			for _, line in string.split(h.read(f), "\n") do
				local names = string.match(line, "^Requires:(.*)") or string.match(line, "^Requires%.private:(.*)")
				for n in string.gmatch(names or "", "[^,%s]+") do
					if string.match(n, "^[%a_][%w_.+%-]*$") then
						wanted[string.lower(n) .. ".pc"] = true
					end
				end
			end
		end
	end
	if h.stat(b.out .. "/lib/cmake") then
		for _, f in h.files(b.out .. "/lib/cmake/**/*.cmake") do
			for n in string.gmatch(h.read(f), "find_dependency%s*%(%s*([%w_%-]+)") do
				wanted[string.lower(n)] = true
			end
		end
	end
	local out = {}
	if next(wanted) == nil then
		return out
	end
	for _, d in b.deps do
		if d.root == b.out then
			continue
		end
		for _, e in h.walk(d.root, 3) do
			local parts = string.split(e.rel, "/")
			if #parts == 3 and wanted[string.lower(parts[3])] then
				if parts[2] == "cmake" or parts[2] == "pkgconfig" and util.ends(parts[3], ".pc") then
					table.insert(out, d.root)
				end
			end
		end
	end
	out = util.unique(out)
	table.sort(out)
	return out
end

-- paths as the templates that launch expands
function exports.storerel(b: Build, p: string): string
	return util.replace(util.replace(p, b.out, "{root}"), b.store, "{store}")
end

function exports.write(h: Host, b: Build)
	local e = exports.of(h, b.out)
	e.libs = linkable(h, b)
	local given = b.spec.exports
	if given == false then
		given = { includeDirs = {}, libDirs = {}, libs = {}, pkgconfigDirs = {}, aclocalDirs = {} }
	end
	for k, v in given or {} do
		(e :: any)[k] = v
	end
	e.name = b.spec.name
	util.extend(e.propagate, required(h, b, e))
	local fields: { { any } } = {
		{ "name", e.name },
		{ "includeDirs", e.includeDirs },
		{ "libDirs", e.libDirs },
		{ "libs", e.libs },
		{ "pkgconfigDirs", e.pkgconfigDirs },
		{ "aclocalDirs", e.aclocalDirs },
		{ "env", e.env },
		{ "propagate", util.unique(e.propagate) },
	}
	if #e.dllDirs > 0 then
		local rel = util.map(e.dllDirs, function(d)
			return exports.storerel(b, d)
		end)
		table.insert(fields, { "dllDirs", rel } :: { any })
	end
	h.mkdir(b.out .. "/nix-support")
	h.write(file(b.out), h.json.encode(h.json.object(fields), 2))
	h.log("exports", h.json.encode(h.json.object(fields)))
end

return exports
