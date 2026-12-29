--!strict
-- Lists, text and names of files. No access to anything
local util = {}

function util.map<A, B>(list: { A }, f: (A) -> B): { B }
	local out = {}
	for i, v in list do
		out[i] = f(v)
	end
	return out
end

function util.filter<A>(list: { A }, f: (A) -> boolean): { A }
	local out = {}
	for _, v in list do
		if f(v) then
			table.insert(out, v)
		end
	end
	return out
end

function util.extend<A>(list: { A }, more: { A })
	table.move(more, 1, #more, #list + 1, list)
end

function util.unique(list: { string }): { string }
	local seen: { [string]: boolean } = {}
	return util.filter(list, function(v)
		local new = not seen[v]
		seen[v] = true
		return new
	end)
end

function util.starts(s: string, with: string): boolean
	return string.sub(s, 1, #with) == with
end

function util.ends(s: string, with: string): boolean
	return with == "" or string.sub(s, -#with) == with
end

-- each `from`, as text and not as a pattern
function util.replace(s: string, from: string, to: string): string
	return table.concat(string.split(s, from), to)
end

function util.basename(p: string): string
	return string.match(p, "([^/]+)/*$") or p
end

function util.dirname(p: string, n: number?): string
	for _ = 1, n or 1 do
		p = string.match(p, "^(.+)/[^/]+/*$") or "/"
	end
	return p
end

-- `..` and `.` taken out as text, for an absolute path
function util.normal(p: string): string
	local out: { string } = {}
	for _, part in string.split(p, "/") do
		if part == ".." then
			table.remove(out)
		elseif part ~= "" and part ~= "." then
			table.insert(out, part)
		end
	end
	return "/" .. table.concat(out, "/")
end

-- the text of a link at `at` that leads to `to`, both absolute
function util.relative_link(at: string, to: string): string
	local from, target = string.split(util.dirname(at), "/"), string.split(to, "/")
	local same = 0
	while same < #from and from[same + 1] == target[same + 1] do
		same += 1
	end
	return string.rep("../", #from - same) .. table.concat(target, "/", same + 1)
end

return util
