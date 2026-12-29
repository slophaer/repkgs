--!strict
-- The functions of host.cpp with their types. A module gets the result as `h` and has nothing else
local types = require("./types")

type Command = types.Command

-- the checker lets a wrong name pass here, and it would do nothing
local function options(o: types.Options?): (string?, { [string]: string }?, string?)
	for k in (o or {}) :: any do
		if k ~= "cwd" and k ~= "vars" and k ~= "stdin" then
			error(`no option {k} (have: cwd vars stdin)`, 3)
		end
	end
	if not o then
		return nil, nil, nil
	end
	return o.cwd, o.vars, o.stdin
end

return function(raw: any): types.Host
	local meta = {}
	local function command(stages: { { string } }): Command
		return (setmetatable({ stages = stages }, meta) :: any) :: Command
	end
	function meta.__concat(a: Command, b: Command): Command
		assert(getmetatable(a :: any) == meta and getmetatable(b :: any) == meta, "a pipe joins two commands")
		local stages = table.clone(a.stages)
		table.move(b.stages, 1, #b.stages, #stages + 1, stages)
		return command(stages)
	end

	return {
		cmd = function(program: string, ...: string): Command
			return command({ { program, ... } })
		end,
		run = function(c, o)
			raw.run(c.stages, options(o))
		end,
		output = function(c, o)
			return raw.output(c.stages, options(o))
		end,
		output_all = function(commands, jobs)
			local stages = {}
			for i, c in commands do
				stages[i] = c.stages
			end
			return raw.output_all(stages, jobs)
		end,
		try_run = function(c, o)
			return raw.try_run(c.stages, options(o))
		end,
		which = raw.which,
		read = raw.read,
		read_start = raw.read_start,
		write = raw.write,
		stat = raw.stat,
		real_path = raw.real_path,
		mkdir = raw.mkdir,
		copy = raw.copy,
		move = raw.move,
		remove = raw.remove,
		link = raw.link,
		set_mode = raw.set_mode,
		files = raw.files,
		walk = raw.walk,
		search = raw.search,
		hash_file = raw.hash_file,
		log = function(kind, text)
			local event = raw.object({ { "action", "msg" }, { "level", 3 }, { "msg", kind .. ": " .. text } } :: any)
			raw.log("@nix " .. raw.to_json(event))
		end,
		json = { decode = raw.from_json, encode = raw.to_json, object = raw.object, keys = raw.keys },
	}
end
