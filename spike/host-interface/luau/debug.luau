--!strict
-- Port of the ELF part of builder/debug.nu
local types = require("./types")
local util = require("./util")

type Host = types.Host
type Build = types.Build
type Entry = types.Entry
type Elf = { file: string, id: string?, ours: boolean, dwarf: boolean, split: boolean, code: boolean }

local function elf_info(text: string): Elf
	local size = string.match(text, "%] %.text%s+PROGBITS%s+%x+ %x+ (%x+)")
	local function has(s: string): boolean
		return string.find(text, s, 1, true) ~= nil
	end
	return {
		file = string.match(text, "^[^\n]*") or "",
		id = string.match(text, "Build ID: (%x+)"),
		ours = has("0xcafe1a7e"), -- the package note that jig links in
		dwarf = has(".debug_info"),
		split = has(".gnu_debuglink"),
		code = size ~= nil and (tonumber(size, 16) or 0) >= 0x100,
	}
end

local function elf_table(h: Host, candidates: { string }, jobs: number): { Elf }
	local elfs = util.filter(candidates, function(f)
		return h.read_start(f, 4) == "\x7fELF"
	end)
	local batches: { { string } } = {}
	for i = 1, #elfs, 64 do
		table.insert(batches, table.move(elfs, i, math.min(i + 63, #elfs), 1, {}))
	end
	local commands = util.map(batches, function(files)
		return h.cmd("llvm-readelf", "-S", "-n", table.unpack(files))
	end)
	local out = {}
	for i, text in h.output_all(commands, jobs) do
		if #batches[i] == 1 then
			table.insert(out, elf_info(batches[i][1] .. "\n" .. text))
			continue
		end
		for k, part in string.split("\n" .. text, "\nFile: ") do
			if k > 1 then
				table.insert(out, elf_info(part))
			end
		end
	end
	return out
end

-- objcopy fails on archives with members that are no objects: those keep their DWARF
local function strip_archives(h: Host, files: { Entry })
	for _, f in files do
		if string.match(f.rel, "%.[ao]$") then
			h.set_mode({ f.path }, "u+w")
			if h.try_run(h.cmd("llvm-objcopy", "--strip-debug", f.path)).code ~= 0 then
				h.log("debug", "DWARF left in " .. f.rel)
			end
		end
	end
end

local debug = {}

function debug.split(h: Host, b: Build, files: { Entry })
	strip_archives(h, files)
	local big = {}
	for _, f in files do
		if f.size > 3072 and not string.match(f.rel, "%.[ao]$") and not util.ends(f.rel, ".rlib") then
			table.insert(big, f.path)
		end
	end
	local groups: { [string]: { string } } = {}
	local ids: { string } = {}
	local foreign = 0
	for _, e in elf_table(h, big, b.jobs) do
		if not e.ours or e.split then
			foreign += 1
		elseif e.dwarf then
			local id = e.id or error("no build-id: " .. e.file)
			if not groups[id] then
				groups[id] = {}
				table.insert(ids, id)
			end
			table.insert(groups[id], e.file)
		elseif e.code then
			error(`debug: linked here but no DWARF: {e.file}. Fix that, or debug = false`)
		end
	end
	if foreign > 0 then
		h.log("debug", `{foreign} ELF files not linked here left as they are`)
	end
	-- one build-id twice is one binary installed twice: one .debug serves both
	local keep, strip = {}, {}
	for _, id in ids do
		local dbg = `{b.outputs.debug}/lib/debug/.build-id/{string.sub(id, 1, 2)}/{string.sub(id, 3)}.debug`
		h.mkdir(util.dirname(dbg))
		h.set_mode(groups[id], "u+w")
		table.insert(keep, h.cmd("llvm-objcopy", "--only-keep-debug", groups[id][1], dbg))
		for _, f in groups[id] do
			table.insert(strip, h.cmd("llvm-objcopy", "--strip-debug", "--add-gnu-debuglink=" .. dbg, f))
		end
	end
	h.output_all(keep, b.jobs)
	h.output_all(strip, b.jobs)
	h.log("debug", `{#ids} files`)
end

return debug
