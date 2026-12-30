--!strict
-- The build record: what builder/prepare.nu made, from the file that the build script wrote
local types = require("./types")

return function(r: any): types.Build
	local c, a = r.ctx, r.attrs
	return {
		out = c.out,
		dest = c.dest,
		store = r.store,
		top = r.top,
		src = c.src,
		build = c.build,
		cache = c.cache,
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
end
