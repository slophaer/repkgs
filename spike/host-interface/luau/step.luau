--!strict
-- luau-host step.luau BUILD.json PHASE ENV.json: an inline step of a package.nix, `luau = ''…''`. Its
-- changes to `env` go to ENV.json, for the phases after it
local build = require("./build")
local host = require("./host")
local prefix = require("./step_prefix")
local types = require("./types")
local util = require("./util")

local function step(raw: any, h: types.Host, b: types.Build, changed: { [string]: string }): types.Step
	local p = b.platform
	local env = setmetatable({}, {
		__index = function(_, name: string): string
			return changed[name] or raw.env(name) or error(`env.{name} is not set`, 2)
		end,
		__newindex = function(_, name: string, value: string)
			if type(value) ~= "string" then
				error(`env.{name}: a {type(value)}, want text`, 2)
			end
			changed[name] = value
		end,
	}) :: any
	local function options(o: types.Options?): types.Options
		local all: any = if o then table.clone(o :: any) else {}
		local vars = table.clone(changed)
		for k, v in all.vars or {} do
			vars[k] = v
		end
		all.vars = vars
		return all
	end
	local function replace(text: string, from: string, to: string): string
		if not string.find(text, from, 1, true) then
			error(`replace: no "{from}" in the text`, 2)
		end
		return util.replace(text, from, to)
	end
	return {
		b = b,
		env = env,
		cmd = h.cmd,
		pipe = h.pipe,
		run = function(c, o)
			h.run(c, options(o))
		end,
		output = function(c, o)
			return h.output(c, options(o))
		end,
		try_run = function(c, o)
			return h.try_run(c, options(o))
		end,
		tool = function(name)
			return h.which(name) or error(`{name} not on PATH`, 2)
		end,
		dep_root = function(name, why)
			for _, d in b.deps do
				if d.name == name then
					return d.root
				end
			end
			error(`{why}: pkgs.{name} must be in dependencies`, 2)
		end,
		read = h.read,
		write = h.write,
		edit = function(path, change)
			h.write(path, change(h.read(path)))
		end,
		replace = replace,
		match = function(text, pattern)
			return string.match(text, pattern) or error(`match: nothing like "{pattern}" in the text`, 2)
		end,
		files = h.files,
		exists = function(path)
			return h.stat(path) ~= nil
		end,
		mkdir = h.mkdir,
		copy = h.copy,
		move = h.move,
		remove = function(path)
			if not h.stat(path) then
				error(`remove {path}: No such file or directory`, 2)
			end
			h.remove(path)
		end,
		try_remove = h.remove,
		link = h.link,
		basename = util.basename,
		dirname = util.dirname,
		cwd = function()
			return h.real_path(".")
		end,
		shlib = function(name, version)
			local v = if not version then "" elseif p.binfmt == "coff" then "-" .. version else "." .. version
			return if p.binfmt == "elf" then `lib{name}{p.ext.shared}{v}` else `lib{name}{v}{p.ext.shared}`
		end,
		linklib = function(name)
			return `lib{name}{p.ext.import or p.ext.shared}`
		end,
		install_bins = function(dir, names)
			h.mkdir(b.out .. "/bin")
			for _, name in names do
				h.copy(`{dir}/{name}`, `{b.out}/bin/{name}`)
			end
		end,
		log = h.log,
	}
end

return function(raw: any, args: { string })
	local h = host(raw)
	local r = h.json.decode(h.read(args[1]))
	local b, changed = build(r), {}
	for _, phase in r.ctx.spec.phases do
		if type(phase) == "table" and phase.name == args[2] and phase.luau then
			raw.load(`./{b.spec.name}: {phase.name}`, `{prefix}{phase.luau}\nend`)(step(raw, h, b, changed))
			local pairs = {}
			for name, value in changed do
				table.insert(pairs, { name, value } :: { any })
			end
			h.write(args[3], h.json.encode(h.json.object(pairs)))
			return
		end
	end
	error(`no step {args[2]}`)
end
