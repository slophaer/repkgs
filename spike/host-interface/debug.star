# Port of the ELF part of builder/debug.nu
load("./paths.star", "paths")


def _elf_info(text):
    code = re_find("\\] \\.text\\s+PROGBITS\\s+[0-9a-f]+ [0-9a-f]+ ([0-9a-f]+)", text)
    build_id = re_find("Build ID: ([0-9a-f]+)", text)
    return struct(
        file=text.split("\n", 1)[0],
        id=build_id[1] if build_id else None,
        ours="0xcafe1a7e" in text,  # the package note that jig links in
        dwarf=".debug_info" in text,
        split=".gnu_debuglink" in text,
        code=int(code[1], 16) >= 0x100 if code else False,
    )


def _elf_table(h, candidates, jobs):
    elfs = [f for f in candidates if h.read_start(f, 4) == "\x7fELF"]

    def batch(files):
        text = h.output(["llvm-readelf", "-S", "-n"] + files)
        if len(files) == 1:
            return [_elf_info(files[0] + "\n" + text)]
        return [_elf_info(t) for t in ("\n" + text).split("\nFile: ")[1:]]

    batches = [elfs[i : i + 64] for i in range(0, len(elfs), 64)]
    return [e for part in h.par(batch, batches, jobs=jobs) for e in part]


# objcopy fails on archives with members that are no objects: those keep their DWARF
def _strip_archives(h, archives):
    h.set_mode([f.path for f in archives], "u+w")
    for f in archives:
        if h.try_run(["llvm-objcopy", "--strip-debug", f.path]).code != 0:
            h.log("debug", "DWARF left in " + f.rel)


def split_debug(h, b, files):
    _strip_archives(h, [f for f in files if re_find("\\.[ao]$", f.rel)])
    big = [f.path for f in files if f.size > 3072 and not re_find("\\.(a|o|rlib)$", f.rel)]
    elfs = _elf_table(h, big, b.njobs)
    bad = [e.file for e in elfs if e.ours and not e.dwarf and not e.split and e.code]
    if bad:
        fail("debug: linked here but no DWARF: %s. Fix that, or debug = false" % " ".join(bad[:3]))
    foreign = [e for e in elfs if not e.ours or e.split]
    if foreign:
        h.log("debug", "%d ELF files not linked here left as they are" % len(foreign))
    groups = {}
    for e in elfs:
        if e.ours and e.dwarf and not e.split:
            groups.setdefault(e.id, []).append(e.file)
    if not groups:
        return
    h.set_mode([f for g in groups.values() for f in g], "u+w")

    # one build-id twice is one binary installed twice: one .debug serves both
    def split(item):
        id, same = item
        dbg = "%s/lib/debug/.build-id/%s/%s.debug" % (b.outputs["debug"], id[:2], id[2:])
        h.mkdir(paths.dirname(dbg))
        h.run(["llvm-objcopy", "--only-keep-debug", same[0], dbg])
        for f in same:
            h.run(["llvm-objcopy", "--strip-debug", "--add-gnu-debuglink=" + dbg, f])

    h.par(split, groups.items(), jobs=b.njobs)
    h.log("debug", "%d files" % len(groups))


debug = struct(split=split_debug)
