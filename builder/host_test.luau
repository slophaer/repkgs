--!strict
-- luau-host host_test.luau LUAU_HOST: must run in an empty directory, with a shell and coreutils on PATH
local host = require "./host"
local lists = require "./lists"
local paths = require "./paths"
local strings = require "./strings"
local types = require "./types"

type Path = types.Path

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
	if not strings.has(tostring(message), want) then
		error(`{message}: want {want}`, 2)
	end
end

local function rels(found: { Path }): string
	return table.concat(
		lists.map(found, function(p: Path)
			return p.rel
		end),
		" "
	)
end

return function(raw: any, args: { string })
	local h = host(raw)
	local top = h.path(if raw.windows then "C:/" else "/")
	local output = h.output
	-- Pipes
	eq(output({ "printf", "%s\n", "b", "a b", "a" }, { "sort" }, { "tail", "-n1" }), "b")
	eq(output({ "sort", input = "z\ny\n" }, { "head", "-n1" }), "y")
	fails("exit code 3", function()
		output({ "sh", "-c", "echo a; exit 3" }, { "cat" })
	end)
	fails("exit code 4", function()
		h.run({ "true" }, { "sh", "-c", "exit 4" }, { "cat" })
	end)
	fails("no-such-program", function()
		output({ "no-such-program" }, { "cat" })
	end)
	local r = h.try({ "sh", "-c", "echo a; echo b >&2; exit 3" }, { "cat" })
	eq(r.code, 3)
	eq(r.out .. r.err, "a\nb\n")
	eq(output({ "yes" }, { "head", "-n1" }), "y")
	eq(output { "printf", "[%s]", { "a", "b c" }, {}, "$x; *" }, "[a][b c][$x; *]")
	eq(#output { "head", "-c", "3000000", "/dev/zero" }, 3000000)
	local slow = h.par({ "3", "1", "2" }, function(n: string): string
		return output { "sh", "-c", `sleep 0.0{n}; echo {n}` }
	end, 3)
	eq(table.concat(slow), "312")
	local none: any = nil
	local shown = h.cwd / "shown"
	h.run { "printf [%s] a  'b c' \"?|'\" ''", stdout = shown }
	eq(shown:read(), "[a][b c][?|'][]")
	h.run { "printf [%s] ? -j?/x ? | tr b d", "a b", 4, { "c d", "" }, stdout = shown }
	eq(shown:read(), "[a d][-j4/x][c d][]")
	h.run { "sh -c 'echo $X $PWD'", cwd = top, env = { X = "1" }, stdout = shown }
	eq(shown:read(), `1 {top}\n`)
	eq(output { "echo ? | tr a ?", "a a", "b" }, "b b")
	eq(h.try("sh -c 'exit 5'").code, 5)
	eq(output({ "echo ?", "a" }, { "sed", "s/a/?/" }), "?")
	fails("$ is not special here", function()
		h.run "echo $HOME"
	end)
	fails("no closing '", function()
		h.run "echo 'a"
	end)
	fails("1 values, but more ?", function()
		h.run { "echo ? ?", "a" }
	end)
	fails("2 values, but 1 ?", function()
		h.run { "echo ?", "a", "b" }
	end)
	fails("0 values, but more ?", function()
		h.run { "echo ?", none }
	end)
	fails("must be a word of its own", function()
		h.run { "echo -I?", { "a" } }
	end)
	fails("a program is missing", function()
		h.run "echo a |"
	end)
	-- 1 waits for 2, so this only ends when both run at once
	local met = h.par({ "1", "2" }, function(n: string): string
		h.run { "sh", "-c", `echo {n} > met{n}; until [ -s met2 ]; do sleep 0.01; done`, cwd = h.cwd }
		local r = h.try { "sh", "-c", "exit $0", n }
		local ok = pcall(function()
			h.run { "false" }
		end)
		return `{r.code} {ok} {(h.cwd / `met{n}`):read(1)}`
	end)
	eq(table.concat(met, ","), "1 false 1,2 false 2")
	local squares = h.par({ 1, 2, 3 }, function(n: number): number
		return n * n
	end, 1)
	eq(table.concat(squares, " "), "1 4 9")
	local nested = h.par({ "a", "b" }, function(n: string): string
		return table.concat(h.par({ n, "c" }, function(m: string): string
			return output { "echo", m }
		end))
	end)
	eq(table.concat(nested, " "), "ac bc")
	fails("first", function()
		h.par({ "first", "second" }, function(n: string): string
			h.sleep(if n == "first" then 0.05 else 0)
			error(n, 0)
		end)
	end)
	local woken = {}
	h.par({ 0.05, 0 }, function(seconds: number): number
		h.sleep(seconds)
		table.insert(woken, seconds)
		return seconds
	end, 2)
	eq(table.concat(woken, " "), "0 0.05")
	local started = 0
	fails("2", function()
		h.par({ 1, 2, 3, 4 }, function(n: number): number
			started += 1
			return if n == 2 then error("2", 0) else n
		end, 1)
	end)
	eq(started, 2) -- nothing starts after a failure
	local missing: any = nil
	fails("value 1 of the text is nil", function()
		local _ = `-I{missing}`
	end)
	fails("value 2 of the text is a table", function()
		local _ = `{1} { {} }`
	end)
	eq(`{1} {true} {h.cwd}`, `1 true {h.cwd.text}`)
	local cwd = h.cwd
	fails("give cwd and env to the program", function()
		h.par({ top.text }, function(dir)
			h.cwd = h.path(dir)
			return 0
		end)
	end)
	h.cwd = cwd
	h.run { "sh", "-c", 'test "$X" = "a b"', env = { X = "a b" } }
	eq(output { "pwd", cwd = top }, top.text)
	h.env.X, h.env.GONE = "1", "2"
	h.env.GONE = nil
	local sh: types.Program = { "sh", "-c", 'echo "$X-$Y-${GONE-none}-$PWD"', env = { Y = "3" }, cwd = top }
	eq(output(sh), `1-3-none-{top}`)
	eq(h.env.Y, nil)
	eq(output { "printenv", "PWD", cwd = top }, top.text)
	eq(output { "printenv", "HERE", env = { HERE = top } }, top.text)
	fails("exec: takes one program", function()
		h.exec "echo a | cat"
	end)
	fails("cwd on program 2 of a pipe", function()
		h.run({ "true" }, { "true", cwd = top })
	end)
	fails("is a boolean", function()
		h.run({ "true", true } :: any)
	end)
	fails("nil at position 3 of true", function()
		h.run { "true", "-x", none, "-y" }
	end)
	fails("nil at position 2 of a list in true", function()
		h.output { "true", { "-x", none, "-y" } }
	end)
	fails("nil at position 2 of a list in echo ?", function()
		h.run { "echo ?", { "-x", none, "-y" } }
	end)
	fails("env: want names and texts", function()
		h.run({ "true", env = { X = { "a" } } } :: any)
	end)
	-- An error shows a long command in full, with the exit code behind it
	fails(": exit code 1", function()
		h.run { "false", string.rep("x", 190), string.rep("y", 190), string.rep("z", 190) }
	end)
	fails("nil at position 1 of a program", function()
		h.run { none, "-y" }
	end)
	local printed = h.cwd / "printed"
	eq(output({ "echo", "a", stdout = printed }, { "tr", "a", "b" }), "")
	eq(printed:read(), "b\n")
	fails("a program has no cdw", function()
		h.run({ "true", cdw = "/" } :: any)
	end)

	-- Run in a separate host, because exit and exec would end this test
	local own_host = h.cwd / "end.luau"
	own_host:write [[return function(raw, args)
		if args[1] == "exit" then raw.exit(10) end
		raw.exec({ "sh", "-c", "pwd; echo $A; read x; echo $x; exit 4" }, { A = "a b", PATH = args[2] }, args[3])
	end]]
	local me = args[1]
	eq(h.try({ me, own_host, "exit" }).code, 10)
	local replaced = h.try { me, own_host, "exec", h.env.PATH, top, input = "in\n" }
	eq(replaced.code, 4)
	eq(replaced.out, `{top}\na b\nin\n`)

	-- Programs are found through b.env.PATH, not the host's own PATH
	local PATH = h.env.PATH
	local tools = (h.cwd / "tools"):mkdir()
	local own = tools / (if raw.windows then "own-tool.cmd" else "own-tool")
	own:write(if raw.windows then "@echo own\r\n" else "#!/bin/sh\necho own\n")
	eq(h.which "own-tool", nil)
	h.env.PATH = h.join_paths { tools.text, PATH }
	if not raw.windows then
		eq(own.executable, false)
		eq(h.which "own-tool", nil)
		own:make_executable()
	end
	eq(own.executable, true)
	eq(h.tool "own-tool", own)
	eq(output { "own-tool" }, "own")
	eq(h.which "/no/such", nil)
	if raw.windows then
		-- cmd.exe would prefer the one in the current directory
		(h.cwd / "own-tool.cmd"):write "@echo wrong\r\n"
		eq(output { "own-tool" }, "own")
		own:write "@echo %1\r\n"
		eq(output { "own-tool", "-Da=b" }, '"-Da=b"');
		(h.cwd / "own-tool.cmd"):remove()
	end
	-- Odd entries do not hide the ones after them
	h.env.PATH = h.join_paths { '"a:b"', "./", "tools/" }
	eq(h.tool "own-tool", own)
	h.env.PATH = tools.text
	eq(h.try({ "sort" }).code, 127)
	fails("sort not on PATH", function()
		h.tool "sort"
	end)
	h.env.PATH = PATH

	-- Path arithmetic
	local unix = paths.maker { windows = false }
	local p = unix "/nix/store/a-x/lib/l"
	eq(`{p} {p.name} {p.parent.name}`, "/nix/store/a-x/lib/l l lib")
	eq((unix "/a/b" / ".././c/d").text, "/a/c/d")
	eq((unix "/a" / "/b").text, "/b")
	eq(unix "/a/b" == unix "/a" / "b", true)
	eq(unix("/nix/store/b-y/lib/m"):from(p.parent), "../../b-y/lib/m")
	eq(unix("/a/b/c"):from(unix "/a"), "b/c")
	eq(unix("/ab"):within(unix "/a"), false)
	local win = paths.maker { windows = true }
	eq(win("c:\\a\\b/..\\c").text, "C:/a/c")
	eq((win "C:/a" / "b\\c").parent.text, "C:/a/b")
	eq((win "C:/a" / "D:/b").text, "D:/b")
	eq(win("C:/").text .. win("C:/a/../..").text, "C:/C:/")
	eq(win("C:/a/b"):from(win "C:/c"), "../a/b")
	fails("no absolute path", function()
		win "/a"
	end)
	fails("a path has no nmae", function()
		return (p :: any).nmae
	end)
	fails("no absolute path", function()
		h.path "a"
	end)

	-- Files
	local here = h.path(raw.real_path ".")
	local dir = (here / "d/e"):mkdir()
	local f = dir / "f"
	f:write "x\n#! /nix/store/a"
	h.run { "chmod", "a-w", f }
	f:replace("store/a", "store/b")
	fails("nothing to replace", function()
		f:replace("store/a", "store/b")
	end)
	eq(f:read(), "x\n#! /nix/store/b")
	eq(f:read(1), "x")
	eq(#f:lines(), 2);
	(dir / "empty"):write ""
	eq(#(dir / "empty"):lines(), 0);
	(dir / "empty"):remove();
	(dir / "l"):link "f";
	(dir / "gone"):link "nowhere"
	h.run { "chmod", "u-w", dir }
	local copy = here / "c"
	(here / "d"):copy(copy)
	eq(rels(copy:links()), "e/gone e/l")
	eq((copy / "e/l").kind, "link")
	eq((copy / "e/gone"):exists(), false)
	eq((copy / "none").kind, nil);
	(copy / "own"):write ""
	f:touch(7);
	(here / "d"):copy(copy)
	eq((copy / "own"):exists(), true)
	eq((copy / "e/f").mtime, "7.000000000")
	eq((copy / "e/f"):read(), f:read());
	(copy / "own"):remove()

	-- Listings are never cached
	eq(#copy:files(), 1)
	local new = copy / "new/x/g"
	new:write "1"
	eq(rels(copy:files()), "e/f new/x/g")
	new:write "22"
	eq(copy:files("g")[1].size, 2)
	h.run { "rm", new }
	eq(#copy:files(), 1);
	(copy / "new"):remove()
	eq(rels(copy:children()), "e");
	(copy / "new"):link "e/f"
	eq(#copy:links(), 2 + 1);
	(copy / "new"):remove()
	eq(#copy:links(), 2)
	eq(#(copy / "none"):files(), 0)

	-- Globs
	eq(rels(copy:files { "!f" }), "")
	eq(rels(copy:files { "!*.o" }), "e/f")
	eq(rels(copy:files "f"), "e/f")
	eq(rels(copy:files "*/f"), "e/f")
	eq(rels(copy:files "**f"), "e/f")
	eq(rels(copy:files { "x", "[ef]" }), "e/f")
	eq(rels(copy:files "*/e/f"), "")
	eq(#copy:glob "f", 0)
	eq(#copy:glob "*/f", 1)
	eq(rels(copy:glob "*"), "")
	eq(rels(copy:glob("*", "any")), "e")
	eq(rels(copy:glob("{e,none}", "any")), "e")
	eq(rels(copy:glob "e/*"), "e/f e/gone e/l")
	eq(top:glob(`{copy}/*/f`)[1], copy / "e/f")
	eq(rels(copy:files { "**/f", "!e/**" }), "")
	eq(rels(copy:files "{x,e}/f"), "e/f")
	eq(rels(here:dirs "c/**"), "c/e")
	eq(rels(here:dirs { "e" }), "c/e d/e")

	-- mtimes keep all digits, on Windows 100 ns
	local time = if raw.windows then "1700000000.123456700" else "1700000000.123456789"
	own:write "1"
	own:touch(time)
	eq(own.mtime, time)
	own:touch(5)
	eq(own.mtime, "5.000000000")
	fails("no time", function()
		own:touch "1.5"
	end)
	fails("no time", function()
		own:touch "99999999999999999999"
	end)
	eq(rels(copy:naming "store/b"), "e/f")
	fails(tostring(here / "none"), function()
		(here / "none"):read()
	end);

	(here / "abc"):write "abc"
	eq((here / "abc"):hash(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
	dir:make_writable();
	(here / "full/f"):write ""
	fails("directory not empty", function()
		(here / "d"):move(here / "full")
	end);
	(here / "d"):move(here / "m/d");
	(here / "abc"):copy(here / "n/abc");
	-- Wine cannot follow a link with ".."
	(here / "o/abc"):link(if raw.windows then here / "abc" else "../abc")
	eq((here / "n/abc"):read() .. (here / "o/abc"):read(), "abcabc")
	eq((here / "d").kind, nil)
	copy:remove()
	copy:remove()

	-- JSON keeps the key order and distinguishes {} from []
	local text = '{"b":{},"a":[],"c":[1,2.5,"\\"é\\n"],"a2":null}'
	eq(h.json.encode(h.json.decode(text)), text)
	eq(h.json.encode(h.json.record({ z = 1, a = 2 }, { "z", "none", "a" })), '{"z":1,"a":2}')
	eq(h.json.pairs(h.json.decode(text))[1][1], "b")
	eq(#h.json.pairs {}, 0)
	-- Loops keep the order too, but skip null
	local seen: { string } = {}
	for key, value in h.json.decode '{"z":1,"none":null,"b":false,"a":3,"0":4}' do
		table.insert(seen, `{key}={value}`)
	end
	eq(table.concat(seen, " "), "z=1 b=false a=3 0=4")
	for _ in h.json.decode "{}" do
		error("an empty object has nothing", 0)
	end
	fails("no object from JSON", function()
		h.json.pairs { a = 1 }
	end)
	fails("json", function()
		h.json.encode { a = 1 }
	end)
	fails("json", function()
		h.json.decode "{"
	end)
	local file = h.cwd / "broken"
	file:write "{"
	fails(`{file}: json`, function()
		h.json.read(file)
	end)
	file:write "a = [1]"
	eq(h.toml.read(file.text).a[1], 1)

	local encoded = h.toml.encode { b = { z = 1, a = { "x" } }, a = {}, c = h.json.object { { "y", 1 }, { "x", {} } } }
	eq(encoded, 'a = []\n\n[b]\na = ["x"]\nz = 1\n\n[c]\ny = 1\nx = []\n')

	eq(h.json.decode '"\\u00e9\\u20ac\\ud83d\\ude00"', "\u{e9}\u{20ac}\u{1f600}")
	for _, escape in { "\\u12g4", "\\u+123", "\\ud83dx", "\\ud83d\\u0041", "\\ude00" } do
		fails("json: error at byte", function()
			h.json.decode(`"{escape}"`)
		end)
	end
	for _, number in { "nan", "-inf", "0x10", "+1", ".5", "1-2", "-" } do
		fails("json: error at byte", function()
			h.json.decode(number)
		end)
	end
	eq(h.json.decode("[-1.5e3]")[1], -1500)

	eq(h.json.encode "\b\f\1", '"\\b\\f\\u0001"')
	eq(h.hash "abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
	eq(strings.hex "\0\255a", "00ff61")
	eq(strings.base64_decode "AP9h", "\0\255a")
	eq(strings.base64_decode "YWI=", "ab")
	eq(strings.base64_decode "", "")
	fails("no base64", function()
		strings.base64_decode "YWI"
	end)

	eq(strings.replace("a.b.", ".", "%1"), "a%1b%1")
	eq(strings.ends("a.exe", ".exe"), true)
	eq(strings.ends("aXexe", ".exe"), false)
	eq(strings.ends("a", ""), true)
	eq(strings.cut_end("a.dll.dll", ".dll"), "a.dll")
	eq(strings.cut_end("adll", ".dll"), "adll")
	eq(strings.cut_end("a", ""), "a")
	eq(strings.trim " \t a b\n\n", "a b")
	eq(strings.trim " \n", "")
	eq(strings.basename "/a/b.c", "b.c")
	eq(strings.basename "b", "b")
	eq(strings.basename "a/b/", "b")
	eq(table.concat(strings.lines "a\n\nb\n", "|"), "a||b")
	eq(table.concat(strings.lines "a\n\n", "|"), "a|")
	eq(#strings.lines "", 0)
	eq(select("#", strings.gsub("aa", "a", "b")), 1)
	eq(table.concat(lists.slice({ 1, 2, 3 }, 2)), "23")
	eq(table.concat(lists.slice({ 1, 2, 3 }, 1, 2)), "12")
	eq(#lists.slice({ 1, 2, 3 }, 1, 9), 3)
	eq(#lists.slice({}, 2), 0)
	eq(#lists.when(nil, "-x", nil), 0)
	eq(table.concat(lists.when(1, "-x", "y")), "-xy")
	fails("when: argument 3 is nil", function()
		lists.when(true, "-x", nil)
	end)
	eq(table.concat(lists.keys { b = 1, a = 2 }), "ab")
	eq(#lists.unique({ "a1", "a2", "b1" }, function(s: string)
		return s:sub(1, 1)
	end), 2)

	-- Loading function bodies
	local n: any = { v = 1 }
	local body = raw.load("-- a comment\nn.w = x\nreturn n.v + x", "pkg: phase", { "n", "x" })
	eq(body(n, 3), 4)
	n.v = 2
	eq(body(n, 5), 7)
	eq(n.w :: any, 5)
	fails("pkg: phase:2: Incomplete statement", function()
		raw.load("local y = 1\ny", "pkg: phase", { "n" })
	end)
	fails("pkg: phase:3: attempt to index nil with 'x'", function()
		raw.load("\n\nreturn n.none.x", "pkg: phase", { "n" })(n)
	end)
	fails("not from a file", raw.load("require('./lists')", "pkg: phase", {}))
	-- Loading a package module
	eq(raw.load("return { lists = require('@builder/lists') }", "/x/own.luau", {})().lists, lists)
	fails("want ./<name>", function()
		(require :: any) "lists"
	end)

	-- `elapsed` measures durations but does not reveal the time of day. Phases do not get it
	local ran = false
	local seconds = raw.elapsed(function()
		h.sleep(0.05)
		ran = true
	end)
	eq(ran, true)
	eq(seconds >= 0.05 and seconds < 5, true)
	fails("as it is", function()
		raw.elapsed(function()
			error("as it is", 0)
		end)
	end)
	eq((h :: any).elapsed, nil)

	-- Only the host gives access to the system
	for _, name in { "io", "os", "debug", "loadstring", "raw", "package", "dofile" } do
		eq((getfenv() :: any)[name], nil)
	end
	h.log("test", "ok")
end
