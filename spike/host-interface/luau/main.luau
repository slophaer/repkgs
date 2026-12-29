--!strict
-- luau-host main.luau BUILD.json: the build record from builder/prepare.nu, then finish
local finish = require("./finish")
local host = require("./host")
local types = require("./types")

return function(raw: any, args: { string })
	local h = host(raw)
	local r = h.json.decode(h.read(args[1]))
	local c, a = r.ctx, r.attrs
	local b: types.Build = {
		out = c.out,
		dest = c.dest,
		store = r.store,
		top = r.top,
		jobs = c.njobs,
		tests_run = c.testsRun,
		deps = c.deps,
		roots = c.roots,
		platform = c.platform,
		spec = c.spec,
		outputs = a.outputs,
		dependencies = a.dependencies,
		build_dependencies = a.buildDependencies,
	}
	finish(h, b)
end
