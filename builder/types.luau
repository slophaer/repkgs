--!strict
-- The builder's interface: paths, programs, and the data of a build. luau-analyze checks every module against it

-- A file, directory or link that may not exist. `dir / "a/b"` joins, and an absolute right side replaces the left.
-- Paths can be used directly in `{path}` interpolation and as program arguments. Methods stop the build when they
-- fail
type PathMeta = {
	__div: (a: Path, b: string | Path) -> Path,
	__eq: (a: Path, b: Path) -> boolean,
	__tostring: (p: Path) -> string,
}
export type Path = typeof(setmetatable(
	{} :: {
		text: string,
		name: string,
		parent: Path,
		rel: string, -- relative to the directory that was listed

		-- Of the link itself, not its target. nil when nothing exists there
		kind: ("file" | "dir" | "link" | "other")?,
		size: number,
		target: string,
		executable: boolean, -- by its owner
		-- "<seconds>.<nanoseconds>" as text, because a number would lose digits that make compares. `touch`
		-- accepts this form or whole seconds
		mtime: string,
		exists: (self: Path) -> boolean, -- follows links

		-- All files below, sorted, optionally filtered by globs (globs.luau). A missing directory gives an empty
		-- list
		files: (self: Path, globs: Globs?) -> { Path },
		dirs: (self: Path, globs: Globs?) -> { Path },
		links: (self: Path) -> { Path },
		children: (self: Path) -> { Path }, -- direct children of any kind
		-- Files and links, plus directories with "any". Relative to this path, unless the glob is absolute
		glob: (self: Path, glob: string, kinds: "any"?) -> { Path },
		-- Files whose content contains `text`
		naming: (self: Path, text: Text, globs: Globs?) -> { Path },

		read: (self: Path, bytes: number?) -> string,
		lines: (self: Path) -> { string }, -- empty for an empty file
		write: (self: Path, text: string) -> (),
		replace: (self: Path, from: Text, to: Text) -> (), -- `from` must be in it
		hash: (self: Path) -> string,
		is_elf: (self: Path) -> boolean,
		touch: (self: Path, mtime: string | number) -> (), -- sets the mtime

		-- write, copy, move and link create missing parent directories. For other programs use mkdir
		mkdir: (self: Path) -> Path,
		-- Keeps mtimes and links, and makes the copy writable. A file goes into `to` if that is a directory, and a
		-- directory is merged into it
		copy: (self: Path, to: Path) -> (),
		-- Like copy, but fails if both are directories and `to` is not empty
		move: (self: Path, to: Path) -> (),
		remove: (self: Path) -> (),
		link: (self: Path, target: Text) -> (), -- creates this path as a link to `target`
		-- Lets the owner read and change it and all below it
		make_writable: (self: Path) -> (),
		-- Lets everybody run this file. Windows decides that by the extension instead
		make_executable: (self: Path) -> (),

		real: (self: Path) -> Path, -- resolves all links
		within: (self: Path, dirs: Path | { Path }) -> boolean, -- whether it is inside one of them
		from: (self: Path, dir: Path) -> string, -- relative to `dir`, with `..` if needed
	},
	{} :: PathMeta
))
export type Text = string | Path
export type Globs = string | { string }

-- A program with its arguments, as a command line or as a list:
--   { "make -j? O=? | tee log", jobs, dir, cwd = x }
--   { "make", `-j{jobs}`, flags }
-- It is a command line if the first text has a space. Each ? is then a value and stays one argument, with spaces
-- too, and a list becomes one argument per item. This is no shell: there are only words, quotes, ? and |
-- In a list, nested lists are spliced in and nothing is split. nil is an error in both.
-- Several programs form a pipe, whose options go on the first one
export type Program = {
	[number]: string | number | Path | { string } | { Path } | { Text },
	cwd: Path?, -- default: b.cwd
	env: ({ [string]: string } | { [string]: Text })?, -- added to b.env. PWD always follows cwd
	input: string?, -- default: empty stdin
	stdout: Path?, -- file for the output of the last program. The caller then gets ""
}
export type Result = { code: number, out: string, err: string }

export type Json = {
	decode: (text: string) -> any,
	read: (file: Text) -> any, -- decodes a file and names it in errors. A string must be an absolute path
	encode: (value: any, indent: number?) -> string,
	object: (pairs: { { any } }) -> any, -- from {{key, value}…}, keeping their order
	record: (value: any, fields: { string }) -> any, -- picks these fields in this order, skipping nil
	-- Back to {{key, value}…}. Looping over the object directly keeps the order too, but skips nulls
	pairs: (object: any) -> { { any } },
}
-- Decoded tables are JSON objects, so they keep their order. Dates are strings
export type Toml = { decode: (text: string) -> any, read: (file: Text) -> any, encode: (value: any) -> string }
export type Yaml = { decode: (text: string) -> any }

export type Exports = {
	name: string,
	includeDirs: { string },
	libDirs: { string },
	libs: { string },
	pkgconfigDirs: { string },
	aclocalDirs: { string },
	env: any, -- a JSON object, because the order matters
	propagate: { string },
	dllDirs: { string }?,
}

export type Dep = Exports & { root: Path }

-- `platform` from nix/package.nix, plus what prepare.luau detects
export type Platform = {
	name: string,
	cpu: string,
	os: string,
	binfmt: "elf" | "macho" | "coff",
	abi: string,
	libc: string,
	posix: boolean,
	names: { [string]: string }, -- cpu name per consumer
	osNames: { [string]: string },
	clangTarget: string,
	gnuTriple: string,
	rustTriple: string,
	opensslTarget: string,
	buildRustTriple: string,
	buildTriple: string,
	cross: boolean,
	transparent: boolean, -- cross, but this machine can run target programs directly
	emulator: { string }, -- program and arguments, empty when not needed
	ext: { shared: string, static: string, import: string?, exe: string },
	hardening: { [string]: boolean },
	sysroot: Path,
	-- nil on platforms without one
	interp: Path?,
	launch: Path?,
	dlaudit: Path?,
	relocStub: Path,
}

export type Tests = {
	run: boolean?,
	separate: boolean?,
	parallel: boolean?,
	version: (boolean | string)?,
	dlopen: { string }?,
}

export type Cc = {
	cflags: { string }?,
	cxxflags: { string }?,
	ldflags: { string }?,
	hardening: (boolean | { [string]: boolean })?,
}

-- The attributes of package.nix, as passed on by nix/package.nix. Build system options are under the system's name
export type Spec = {
	name: string,
	version: string,
	debug: boolean,
	prebuilt: boolean | string,
	root: string?, -- project directory within the source
	uses: { string }?,
	phases: { any }, -- phase names, or { name, run } for inline ones
	bin: { string }?,
	install: { [string]: string | { string } }?,
	links: { [string]: string }?,
	env: { [string]: string }?,
	exports: any, -- false, or overrides for some fields of Exports
	tests: Tests?,
	cc: Cc?,
	sys: { string }?,
	lock_dirs: { string }?, -- docs/uptrack.md
	features: { [string]: any }?,
	[string]: any,
}

-- Available before a build is set up
export type Host = {
	-- The complete environment of every program. Nothing is inherited, and assigning nil removes a variable
	env: { [string]: string },
	cwd: Path, -- where programs run. Set to the workdir before each phase
	njobs: number, -- defaults to the number of cpus
	trace: boolean, -- log each command line, on by default

	-- Must be absolute: "/a", or "C:/a" and "C:\a" on Windows. The text of a path always has "/"
	path: (text: string) -> Path,
	-- For variables such as PATH, which separate directories with ":", or ";" on Windows
	join_paths: <T>(dirs: { T }) -> string,
	split_paths: (list: string) -> { string }, -- without empty entries
	which: (name: string) -> Path?, -- searches b.env.PATH without resolving links
	tool: (name: string) -> Path, -- like `which`, but fails when missing

	run: (...string | Program) -> (),
	output: (...string | Program) -> string, -- without trailing newlines
	try: (...string | Program) -> Result, -- returns the exit code instead of failing
	-- Replaces this process with the program, which gets the terminal, signals and exit code. Only for tools
	exec: (program: string | Program) -> never,
	-- Runs f(item) for all items and returns the results in the same order. While one call waits for its program
	-- or sleeps, the others go on. Lua code itself runs on one cpu. `jobs` calls at once, defaults to njobs
	par: <T, R>(items: { T }, f: (T) -> ...R, jobs: number?) -> { R },
	sleep: (seconds: number) -> (),
	-- Compiles `text` as the body of a function with parameters `names`. Errors show `name` and the line within
	-- `text`
	load: (text: string, name: string, names: { string }) -> (...any) -> ...any,
	log: (kind: string, text: string) -> (), -- kind "phase" starts a new phase named `text`
	hash: (text: string) -> string, -- sha256 in hex. For files use path:hash()
	json: Json,
	toml: Toml,
	yaml: Yaml,
}

-- A host plus everything that belongs to one build
export type Build = Host & {
	src: Path,
	build: Path,
	out: Path,
	dest: Path,
	store: Path,
	top: Path,
	debug: Path,
	builder: Path, -- builder/, including its data files such as sys-libs.json
	seed: Path, -- bin/ of the static bootstrap tools
	tests_run: boolean,
	cache: boolean, -- whether jigd is reachable
	deps: { Dep },
	roots: { Path },
	platform: Platform,
	spec: Spec,
	dependencies: { Path },
	build_dependencies: { Path },

	template: (text: Text) -> string, -- replaces our prefix with {root} and the store with {store}, which launch expands
}

return nil
