--!strict
-- luau-host host_test.luau, in an empty folder
local host = require("./host")
local types = require("./types")
local util = require("./util")

local function eq(a: any, b: any)
	if a ~= b then
		error(`{a} is not {b}`, 2)
	end
end

local function fails(want: string, f: () -> ())
	local ok, message = pcall(f)
	if ok then
		error("no failure, want " .. want, 2)
	end
	if not string.find(tostring(message), want, 1, true) then
		error(`{message}: want {want}`, 2)
	end
end

return function(raw: any)
	local h = host(raw)
	local function sh(text: string)
		return h.cmd("sh", "-c", text)
	end
	-- pipes: the cases of ../host_test.star
	eq(h.output(h.pipe(h.cmd("printf", "%s\n", "b", "a b", "a"), h.cmd("sort"), h.cmd("tail", "-n1"))), "b")
	eq(h.output(h.pipe(h.cmd("sort"), h.cmd("head", "-n1")), { stdin = "z\ny\n" }), "y")
	fails("exit code 3", function()
		h.output(h.pipe(sh("echo a; exit 3"), h.cmd("cat")))
	end)
	fails("exit code 4", function()
		h.run(h.pipe(h.cmd("true"), sh("exit 4"), h.cmd("cat")))
	end)
	fails("no-such-program", function()
		h.output(h.pipe(h.cmd("no-such-program"), h.cmd("cat")))
	end)
	local r = h.try_run(h.pipe(sh("echo a; echo b >&2; exit 3"), h.cmd("cat")))
	eq(r.code, 3)
	eq(r.out .. r.err, "a\nb\n")
	eq(h.output(h.pipe(h.cmd("yes"), h.cmd("head", "-n1"))), "y")
	eq(h.output(h.pipe(h.cmd("printf", "%s", "a | b; $x *"), h.cmd("cat"))), "a | b; $x *")
	eq(#h.pipe(h.cmd("touch", "made"), h.cmd("cat")).stages, 2)
	eq(h.stat("made"), nil)
	eq(h.output(h.cmd("echo", { "a", "b" }, "c", {})), "a b c")
	eq(#h.output(h.cmd("head", "-c", "3000000", "/dev/zero")), 3000000)
	local slow = util.map({ "3", "1", "2" }, function(n)
		return sh(`sleep 0.0{n}; echo {n}`)
	end)
	eq(table.concat(h.output_all(slow, 3)), "312")
	h.run(sh('test "$X" = "a b"'), { vars = { X = "a b" } })
	eq(h.output(h.cmd("pwd"), { cwd = "/" }), "/")

	fails("no option cdw", function()
		h.run(h.cmd("true"), { cdw = "/" } :: any)
	end)

	-- files
	h.mkdir("d/e")
	h.write("d/e/f", "x\n#! /nix/store/a")
	h.set_mode({ "d/e/f" }, "a-w")
	h.write("d/e/f", "x\n#! /nix/store/b")
	h.link("f", "d/e/l")
	h.link("nowhere", "d/e/gone")
	h.set_mode({ "d/e" }, "u-w")
	h.copy("d", "c")
	local names = util.map(h.walk("c"), function(e: types.Entry)
		return e.rel .. ":" .. e.kind
	end)
	eq(table.concat(names, " "), "e:dir e/f:file e/gone:link e/l:link")
	eq(#h.walk("c", 1), 1)
	eq(table.concat(h.files("d/**/f"), " "), "d/e/f")
	eq(table.concat(h.files("d/*"), " "), "")
	eq(table.concat(h.files("d/*", "dir"), " "), "d/e")
	eq(#h.search({ "d/e/f" }, nil, "^#! ?/nix/store/"), 1)
	eq(#h.search({ "d/e/f" }, nil, "^/nix/store/"), 0)
	eq(#h.search({ "d/e/f" }, "store/b"), 1)
	fails("No such file", function()
		h.search({ "d/none" }, "x")
	end)
	fails("No such file", function()
		h.read("d/none")
	end)
	h.write("abc", "abc")
	eq(h.hash_file("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
	h.set_mode({ "d/e" }, "u+w")
	h.move("d", "m")
	eq(h.stat("d"), nil)
	h.remove("c")
	h.remove("c")

	-- JSON keeps the order of keys, and an empty object is no empty list
	local text = '{"b":{},"a":[],"c":[1,2.5,"\\"é\\n"],"a2":null}'
	eq(h.json.encode(h.json.decode(text)), text)
	eq(h.json.encode(h.json.object({ { "z", 1 }, { "a", 2 }, { "z", 3 } } :: { { any } })), '{"z":3,"a":2}')
	fails("json", function()
		h.json.encode({ a = 1 })
	end)
	fails("json", function()
		h.json.decode("{")
	end)

	eq(util.relative_link("/nix/store/a-x/lib/l", "/nix/store/b-y/lib/m"), "../../b-y/lib/m")
	eq(util.normal("/a/b/../c/./d"), "/a/c/d")
	eq(util.replace("a.b.", ".", "%1"), "a%1b%1")

	-- nothing reaches the system but `h`
	for _, name in { "io", "os", "debug", "loadstring", "raw", "package", "dofile" } do
		eq((getfenv() :: any)[name], nil)
	end
	h.log("test", "ok")
end
