--!strict
-- Implements the `Path` type documented in types.luau
local globs = require "./globs"
local lists = require "./lists"
local strings = require "./strings"
local types = require "./types"

local insert = table.insert

type Path = types.Path

-- Resolves `.` and `..` without touching the file system
local function normal(root: string, below: string): string
	local out: { string } = {}
	for _, part in below:split "/" do
		if part == ".." then
			table.remove(out)
		elseif part ~= "" and part ~= "." then
			insert(out, part)
		end
	end
	return root .. table.concat(out, "/")
end

local METADATA = strings.words "kind size target executable mtime"

local paths = {}

function paths.is(value: any): boolean
	local meta: any = if type(value) == "table" then getmetatable(value) else nil
	return type(meta) == "table" and meta.is_path == true
end

-- Unlike a path, which is a table too
function paths.is_list(value: any): boolean
	return type(value) == "table" and not paths.is(value)
end

-- Returns the constructor, which only accepts absolute paths
function paths.maker(raw: any): (text: string) -> Path
	local methods: any = {}
	local meta: any = { is_path = true }

	-- What an absolute path starts with: "/", or a drive such as "C:/". Windows accepts "/" between directories
	-- almost everywhere, so paths look the same on every system
	local function root(text: string): string?
		return (text:match(if raw.windows then "^%a:[/\\]" else "^/"))
	end

	local function path(text: string, rel: string?): Path
		local clean = if raw.windows then strings.replace(text:sub(1, 1):upper() .. text:sub(2), "\\", "/") else text
		local start = assert(root(clean), text .. " is no absolute path")
		return setmetatable({ text = normal(start, clean:sub(#start + 1)), rel = rel } :: any, meta) :: any
	end

	-- An empty `kinds` means all of them
	local function list(dir: Path, depth: number, kinds: { string }, wanted: types.Globs?): { Path }
		local rels: { string } = raw.walk(dir.text, depth, kinds)
		if wanted then
			rels = lists.filter(rels, globs.matcher(if type(wanted) == "string" then { wanted } else wanted))
		end
		return lists.map(rels, function(rel): Path
			return path(`{dir}/{rel}`, rel)
		end)
	end

	function meta.__div(dir: Path, below: types.Text): Path
		local text = tostring(below)
		return path(if root(text) then text else `{dir.text}/{text}`)
	end
	function meta.__eq(a: Path, b: Path): boolean
		return a.text == b.text
	end
	function meta.__tostring(p: Path): string
		return p.text
	end
	function meta.__index(p: Path, key: string): any
		if methods[key] then
			return methods[key]
		elseif key == "name" or key == "rel" then
			return strings.basename(p.text)
		elseif key == "parent" then
			return p / ".."
		elseif table.find(METADATA, key) then
			local e = raw.stat(p.text)
			return if e then e[key] else nil
		end
		return error(`a path has no {key}`, 2)
	end

	function methods.exists(p: Path): boolean
		return raw.stat(p.text, true) ~= nil
	end
	function methods.files(p: Path, wanted: types.Globs?): { Path }
		return list(p, 0, { "file" }, wanted)
	end
	function methods.dirs(p: Path, wanted: types.Globs?): { Path }
		return list(p, 0, { "dir" }, wanted)
	end
	function methods.links(p: Path): { Path }
		return list(p, 0, { "link" })
	end
	function methods.children(p: Path): { Path }
		return list(p, 1, {})
	end
	function methods.glob(p: Path, glob: string, kinds: "any"?): { Path }
		local start = root(glob)
		if start then
			return path(start):glob(glob:sub(#start + 1), kinds)
		end
		local walked: { [string]: { string } } = {}
		local found: { string } = {}
		for _, g in globs.expand(glob) do
			if not globs.magic(g) then
				-- A literal name must exist, but a pattern also finds broken links
				local kind = (p / g).kind
				if kind and (kinds or kind ~= "dir") and (p / g):exists() then
					insert(found, g)
				end
				continue
			end
			-- Walk only below the literal prefix, and only as deep as the pattern reaches
			local root = string.match(g:match "^[^*?%[]*" :: string, "^.*/") or ""
			local below = g:sub(#root + 1)
			local depth = if strings.has(below, "**") then 0 else #below:split "/"
			local key = `{depth} {root}`
			if not walked[key] then
				local dir = raw.stat((p / root).text, true)
				walked[key] = if dir and dir.kind == "dir"
					then raw.walk((p / root).text, depth, if kinds then {} else { "file", "link", "other" })
					else {}
			end
			local pattern = globs.pattern(below)
			for _, rel in walked[key] do
				if rel:match(pattern) then
					insert(found, root .. rel)
				end
			end
		end
		table.sort(found)
		return lists.map(lists.unique(found), function(rel): Path
			return path(`{p}/{rel}`, rel)
		end)
	end
	function methods.naming(p: Path, text: types.Text, wanted: types.Globs?): { Path }
		local by_text: { [string]: Path } = {}
		local texts = lists.map(p:files(wanted), function(f: Path): string
			by_text[f.text] = f
			return f.text
		end)
		return lists.map(raw.search(texts, tostring(text)), function(f: string)
			return by_text[f]
		end)
	end
	function methods.read(p: Path, bytes: number?): string
		return raw.read(p.text, bytes)
	end
	function methods.lines(p: Path): { string }
		local text = p:read()
		return strings.lines(text)
	end
	function methods.is_elf(p: Path): boolean
		return p:read(4) == "\x7fELF"
	end
	function methods.touch(p: Path, mtime: string | number)
		raw.touch(p.text, tostring(mtime))
	end
	function methods.write(p: Path, text: string)
		raw.write(p.text, text)
	end
	function methods.replace(p: Path, from: types.Text, to: types.Text)
		local text = p:read()
		-- Nothing to replace means that a new version changed the file, and the edit would be lost unnoticed
		assert(strings.has(text, tostring(from)), `{p}: nothing to replace, no "{from}" in it`)
		p:write(strings.replace(text, from, to))
	end
	function methods.hash(p: Path): string
		return raw.hash_file(p.text)
	end
	function methods.mkdir(p: Path): Path
		raw.mkdir(p.text)
		return p
	end
	function methods.copy(p: Path, to: Path)
		raw.copy(p.text, to.text)
	end
	function methods.move(p: Path, to: Path)
		raw.move(p.text, to.text)
	end
	function methods.remove(p: Path)
		raw.remove(p.text)
	end
	function methods.link(p: Path, target: types.Text)
		raw.link(tostring(target), p.text)
	end
	function methods.make_writable(p: Path)
		raw.make_writable(p.text)
	end
	function methods.make_executable(p: Path)
		raw.make_executable(p.text)
	end
	function methods.real(p: Path): Path
		return path(raw.real_path(p.text))
	end
	function methods.within(p: Path, dirs: Path | { Path }): boolean
		local list = if paths.is(dirs) then { dirs :: Path } else dirs :: { Path }
		return lists.any(list, function(dir: Path)
			return strings.starts(p.text, dir.text .. "/")
		end)
	end
	function methods.from(p: Path, dir: Path): string
		local to, base = p.text:split "/", dir.text:split "/"
		local same = 0
		while same < #base and base[same + 1] == to[same + 1] do
			same += 1
		end
		local up = table.create(#base - same, "..")
		return table.concat(lists.concat(up, lists.slice(to, same + 1)), "/")
	end

	return function(text: string): Path
		return path(text)
	end
end

return paths
