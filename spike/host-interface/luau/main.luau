--!strict
-- luau-host main.luau BUILD.json: the build record from builder/prepare.nu, then finish
local build = require("./build")
local finish = require("./finish")
local host = require("./host")

return function(raw: any, args: { string })
	local h = host(raw)
	finish(h, build(h.json.decode(h.read(args[1]))))
end
