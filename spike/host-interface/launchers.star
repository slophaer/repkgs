# Port of the ELF part of builder/launchers.nu
load("./exports.star", "exports")
load("./paths.star", "paths")


# the part of the launch records that is the same for each entry of bin/
def _runtime_env(h, b):
    merged = {}
    for d in b.dependencies:
        merged |= exports.of(h, d)["env"]
    path = [exports.storerel(b, d + "/bin") for d in b.dependencies if h.stat(d + "/bin", follow=True)]
    out = dict(PATH=dict(prepend=path)) if path else {}
    return out | {k: dict(default=exports.storerel(b, v)) for k, v in merged.items()}


# a #! line for whoever puts the script on PATH
def _by_name(h, f, program):
    text = h.read(f)
    h.write(f, "#!/usr/bin/env " + paths.basename(program) + text[text.index("\n") :])


# (program, args), or None when the script can stay as it is
def _interpreter(h, b, f, head, owners, inject):
    line = head.split("\n")[0][2:].split()
    if line[0] == "/bin/sh" and not inject:
        return None
    interp = line[1:] if paths.basename(line[0]) == "env" else line
    stored = interp[0].startswith(b.store + "/")
    if stored and not any([interp[0].startswith(d + "/") for d in owners]):
        h.log("script", "bin/%s: #!%s is a build tool, not a dependency" % (paths.basename(f), interp[0]))
        _by_name(h, f, interp[0])
        return None
    if stored or interp[0] == "/bin/sh":
        program = interp[0]
    else:
        found = [d + "/bin/" + paths.basename(interp[0]) for d in owners]
        found = [p for p in found if h.stat(p, follow=True)]
        if not found:
            return None
        program = found[0]
    # a #! into our own prefix would dangle
    if interp[0].startswith(b.out + "/"):
        _by_name(h, f, interp[0])
    return program, interp[1:]


# the record for one entry without its env, or None to leave the file alone
def _target(h, b, e, owners, inject):
    rel = lambda p: exports.storerel(b, p)
    head = h.read_start(e.path, 256)
    real = "{root}/bin/." + e.rel
    if head.startswith("#!"):
        i = _interpreter(h, b, e.path, head, owners, inject)
        if not i:
            return None
        # a script behind a link runs by its real path, so that its $0 logic holds
        script = rel(h.real_path(e.path)) if e.kind == "link" else real
        return dict(program=rel(i[0]), args=i[1] + [script])
    if not head.startswith("\x7fELF"):
        return None
    if b.spec.get("prebuilt") == "ldso":
        if "INTERP" in h.output(["llvm-readelf", "--program-headers", e.path]):
            libs = [paths.dirname(b.platform["interp"])]
            libs += [d["root"] + "/" + r for d in b.deps for r in d["libDirs"]]
            library_path = ":".join([rel(p) for p in libs])
            args = ["--argv0", "{self}", "--library-path", library_path, real]
            return dict(program=rel(b.platform["interp"]), args=args)
    if inject:
        return dict(program=real, argv0="{argv0}")
    return None


def main(h, b):
    bindir = b.out + "/bin"
    if not h.stat(bindir, follow=True):
        return
    shared = _runtime_env(h, b)
    owners = [b.out] + b.dependencies
    for e in h.walk(bindir, depth=1):
        if e.rel.startswith(".") or not h.stat(e.path, follow=True):
            continue
        record = "%s/.%s.launch" % (bindir, e.rel)
        if h.stat(record):
            continue
        # python3 -> python3.14
        if e.kind == "link":
            to = e.target if e.target.startswith("/") else bindir + "/" + e.target
            if paths.dirname(paths.normal(to)) == bindir:
                continue
        t = _target(h, b, e, owners, bool(shared))
        if not t:
            continue
        # bin/.<name> is in the same directory, so RUNPATHs relative to $ORIGIN keep working
        h.move(e.path, "%s/.%s" % (bindir, e.rel))
        h.write(record, to_json(dict(env=shared) | t))
        h.link(b.platform["launch"], e.path)
        h.log("launcher", "bin/%s -> %s" % (e.rel, t["program"]))


launchers = struct(main=main)
