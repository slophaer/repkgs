--!strict
-- The host interface and the data of a build, as types. luau-analyze checks every module against them.

export type Entry = {
	path: string,
	rel: string,
	kind: "file" | "dir" | "link" | "other",
	target: string, -- of a link
	size: number,
	mode: number,
	mtime: number,
}

-- `cmd("tar", "-c", d) .. cmd("zstd")` is a pipe: Luau has no operator | that a value can define
type CommandMeta = { __concat: (a: Command, b: Command) -> Command }
export type Command = typeof(setmetatable({} :: { stages: { { string } } }, {} :: CommandMeta))

export type Options = { cwd: string?, vars: { [string]: string }?, stdin: string? }
export type Result = { code: number, out: string, err: string }
export type Json = {
	decode: (text: string) -> any,
	encode: (value: any, indent: number?) -> string,
	object: (pairs: { { any } }) -> any, -- {{key, value}…}, in this order
	keys: (object: any) -> { string },
}

-- Every function stops the build when it fails. Only try_run gives a failure back
export type Host = {
	cmd: (program: string, ...string) -> Command,
	run: (command: Command, options: Options?) -> (),
	output: (command: Command, options: Options?) -> string,
	output_all: (commands: { Command }, jobs: number) -> { string },
	try_run: (command: Command, options: Options?) -> Result,
	which: (name: string) -> string?,
	read: (path: string) -> string,
	read_start: (path: string, bytes: number) -> string,
	write: (path: string, data: string) -> (),
	stat: (path: string, follow: boolean?) -> Entry?,
	real_path: (path: string) -> string,
	mkdir: (path: string) -> (),
	copy: (from: string, to: string, links: ("keep" | "follow")?) -> (),
	move: (from: string, to: string) -> (),
	remove: (path: string) -> (),
	link: (target: string, path: string) -> (),
	set_mode: (paths: { string }, change: string, recursive: boolean?) -> (),
	files: (pattern: string) -> { string },
	walk: (dir: string, depth: number?) -> { Entry },
	search: (files: { string }, text: string?, pattern: string?) -> { string },
	hash_file: (path: string) -> string,
	log: (kind: string, text: string) -> (),
	json: Json,
}

export type Exports = {
	name: string,
	includeDirs: { string },
	libDirs: { string },
	libs: { string },
	pkgconfigDirs: { string },
	aclocalDirs: { string },
	env: { [string]: string },
	propagate: { string },
	dllDirs: { string },
}

export type Dep = { name: string, root: string, libDirs: { string } }

export type Platform = {
	binfmt: string,
	cross: boolean,
	ext: { shared: string, import: string? },
	interp: string,
	launch: string,
	dlaudit: string,
}

-- the part of package.nix that finish reads
export type Spec = {
	name: string,
	version: string,
	debug: boolean,
	prebuilt: (boolean | string)?,
	bin: { string }?,
	install: { [string]: string | { string } }?,
	links: { [string]: string }?,
	exports: any, -- false, or some fields of Exports
	tests: { version: (boolean | string)?, dlopen: { string }? }?,
}

export type Build = {
	out: string,
	dest: string,
	store: string,
	top: string,
	jobs: number,
	tests_run: boolean,
	deps: { Dep },
	roots: { string },
	platform: Platform,
	spec: Spec,
	outputs: { [string]: string },
	dependencies: { string },
	build_dependencies: { string },
}

return nil
