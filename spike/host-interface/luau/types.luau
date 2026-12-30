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

-- one program, or more in a pipe
export type Command = { stages: { { string } } }
-- a list stands for its items: cmd("sh", "configure", cross, "--prefix=/usr")
export type Arg = string | { string }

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
	cmd: (program: string, ...Arg) -> Command,
	pipe: (...Command) -> Command, -- the build stops when any of them fails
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
	files: (pattern: string, kind: "dir"?) -> { string },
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
	name: string,
	os: string,
	cpu: string,
	binfmt: "elf" | "macho" | "coff",
	gnuTriple: string,
	names: { [string]: string },
	osNames: { [string]: string },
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
	src: string,
	build: string,
	cache: boolean,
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

-- What an inline step of a package.nix has, each by its bare name (step.luau)
export type Step = {
	b: Build,
	env: { [string]: string }, -- a change is for the commands after it and for later phases
	cmd: (program: string, ...Arg) -> Command,
	pipe: (...Command) -> Command,
	run: (command: Command, options: Options?) -> (),
	output: (command: Command, options: Options?) -> string,
	try_run: (command: Command, options: Options?) -> Result,
	tool: (name: string) -> string, -- where it is on PATH
	dep_root: (name: string, why: string) -> string,
	read: (path: string) -> string,
	write: (path: string, data: string) -> (),
	edit: (path: string, change: (text: string) -> string) -> (),
	replace: (text: string, from: string, to: string) -> string, -- as text. `from` must be there
	match: (text: string, pattern: string) -> string, -- the first (capture). It must be there
	files: (pattern: string, kind: "dir"?) -> { string },
	exists: (path: string) -> boolean,
	mkdir: (path: string) -> (),
	copy: (from: string, to: string, links: ("keep" | "follow")?) -> (),
	move: (from: string, to: string) -> (),
	remove: (path: string) -> (), -- it must be there
	try_remove: (path: string) -> (),
	link: (target: string, path: string) -> (),
	basename: (path: string) -> string,
	dirname: (path: string, up: number?) -> string,
	cwd: () -> string,
	shlib: (name: string, version: string?) -> string,
	linklib: (name: string) -> string,
	install_bins: (dir: string, names: { string }) -> (),
	log: (kind: string, text: string) -> (),
}

return nil
