--!strict
-- Port of the ELF part of builder/launchers.nu
local exports = require("./exports")
local types = require("./types")
local util = require("./util")

type Host = types.Host
type Build = types.Build
type Fields = { { any } }

-- the part of the launch records that is the same for each entry of bin/
local function runtime_env(h: Host, b: Build): Fields
	local out: Fields = {}
	local path = {}
	for _, d in b.dependencies do
		if h.stat(d .. "/bin", true) then
			table.insert(path, exports.storerel(b, d .. "/bin"))
		end
	end
	if #path > 0 then
		table.insert(out, { "PATH", h.json.object({ { "prepend", path } :: { any } }) })
	end
	for _, d in b.dependencies do
		local e = exports.of(h, d)
		for _, k in h.json.keys(e.env) do
			table.insert(out, { k, h.json.object({ { "default", exports.storerel(b, e.env[k]) } }) })
		end
	end
	return out
end

-- a #! line for whoever puts the script on PATH
local function by_name(h: Host, f: string, program: string)
	local text = h.read(f)
	h.write(f, "#!/usr/bin/env " .. util.basename(program) .. (string.match(text, "\n.*") or ""))
end

type Interpreter = { program: string, args: { string } }

-- nil when the script can stay as it is
local function interpreter(h: Host, b: Build, f: string, head: string, owners: { string }, inject: boolean): Interpreter?
	local words: { string } = {}
	for w in string.gmatch(string.match(head, "^#!([^\n]*)") or "", "%S+") do
		table.insert(words, w)
	end
	if words[1] == "/bin/sh" and not inject then
		return nil
	end
	if util.basename(words[1]) == "env" then
		table.remove(words, 1)
	end
	local program = table.remove(words, 1) or error("no program in #! of " .. f)
	local stored = util.starts(program, b.store .. "/")
	local function owned(d: string): boolean
		return util.starts(program, d .. "/")
	end
	if stored and #util.filter(owners, owned) == 0 then
		h.log("script", `bin/{util.basename(f)}: #!{program} is a build tool, not a dependency`)
		by_name(h, f, program)
		return nil
	end
	local found: string? = nil
	if stored or program == "/bin/sh" then
		found = program
	else
		for _, d in owners do
			local p = d .. "/bin/" .. util.basename(program)
			if not found and h.stat(p, true) then
				found = p
			end
		end
	end
	if not found then
		return nil
	end
	-- a #! into our own prefix would dangle
	if owned(b.out) then
		by_name(h, f, program)
	end
	return { program = found, args = words }
end

-- the record for one entry without its env, or nil to leave the file alone
local function target(h: Host, b: Build, e: types.Entry, owners: { string }, inject: boolean): Fields?
	local function rel(p: string): string
		return exports.storerel(b, p)
	end
	local head = h.read_start(e.path, 256)
	local real = "{root}/bin/." .. e.rel
	if util.starts(head, "#!") then
		local i = interpreter(h, b, e.path, head, owners, inject)
		if not i then
			return nil
		end
		-- a script behind a link runs by its real path, so that its $0 logic holds
		table.insert(i.args, if e.kind == "link" then rel(h.real_path(e.path)) else real)
		return { { "program", rel(i.program) }, { "args", i.args } :: { any } }
	end
	if not util.starts(head, "\x7fELF") then
		return nil
	end
	if b.spec.prebuilt == "ldso" then
		local headers = h.output(h.cmd("llvm-readelf", "--program-headers", e.path))
		if string.find(headers, "INTERP", 1, true) then
			local libs = { rel(util.dirname(b.platform.interp)) }
			for _, d in b.deps do
				for _, r in d.libDirs do
					table.insert(libs, rel(d.root .. "/" .. r))
				end
			end
			local args = { "--argv0", "{self}", "--library-path", table.concat(libs, ":"), real }
			return { { "program", rel(b.platform.interp) }, { "args", args } :: { any } }
		end
	end
	return if inject then { { "program", real }, { "argv0", "{argv0}" } } else nil
end

return function(h: Host, b: Build)
	local bindir = b.out .. "/bin"
	if not h.stat(bindir, true) then
		return
	end
	local shared = runtime_env(h, b)
	local owners = { b.out }
	util.extend(owners, b.dependencies)
	for _, e in h.walk(bindir, 1) do
		local record = `{bindir}/.{e.rel}.launch`
		if util.starts(e.rel, ".") or not h.stat(e.path, true) or h.stat(record) then
			continue
		end
		-- python3 -> python3.14
		if e.kind == "link" then
			local to = if util.starts(e.target, "/") then e.target else bindir .. "/" .. e.target
			if util.dirname(util.normal(to)) == bindir then
				continue
			end
		end
		local t = target(h, b, e, owners, #shared > 0)
		if not t then
			continue
		end
		-- bin/.<name> is in the same directory, so RUNPATHs relative to $ORIGIN keep working
		h.move(e.path, `{bindir}/.{e.rel}`)
		table.insert(t, 1, { "env", h.json.object(shared) })
		h.write(record, h.json.encode(h.json.object(t)))
		h.link(b.platform.launch, e.path)
		h.log("launcher", `bin/{e.rel} -> {t[2][2]}`)
	end
end
