# Port of builder/finish.nu for ELF, against the host interface (host.star). Not ported: Mach-O and
# COFF, `prebuilt = true` (implant.nu), tests.separate, the summary of jig's log.
load("./debug.star", "debug")
load("./exports.star", "exports")
load("./launchers.star", "launchers")
load("./paths.star", "paths")


def _exists(h, p):
    return h.stat(p, follow=True) != None


# spec.install {"<dest under $out>": glob | [globs]} and spec.links {"<path>": "<target>"}
def _install_map(h, b):
    for dest, globs in (b.spec.get("install") or {}).items():
        to = b.out + "/" + dest
        found = [f for g in (globs if type(globs) == "list" else [globs]) for f in h.files(g)]
        if not found:
            fail("install %s: nothing matches %s" % (dest, globs))
        if dest.endswith("/") or len(found) > 1:
            h.mkdir(to)
        else:
            h.mkdir(paths.dirname(to))
        for f in found:
            h.copy(f, to)
    for path, target in (b.spec.get("links") or {}).items():
        h.mkdir(paths.dirname(b.out + "/" + path))
        h.link(target, b.out + "/" + path)


def _bins(h, b, root):
    name = b.spec["name"]
    return b.spec.get("bin") or ([name] if _exists(h, "%s/bin/%s" % (root, name)) else [])


# docs, and junk with absolute paths or timestamps. Gives the files that are left
def _prune(h, b):
    for d in ["share/doc", "share/info", "share/gtk-doc"]:
        h.remove(b.out + "/" + d)
    files = [e for e in h.walk(b.out) if e.kind == "file"]
    for e in files:
        if re_find("(\\.la|/perllocal\\.pod|/\\.packlist|^lib/charset\\.alias)$", e.rel):
            h.remove(e.path)
    gz = [e.path for e in files if re_find("^share/man/.*\\.gz$", e.rel)]
    if gz:
        h.run(["gzip", "-d"] + gz)
    pch = [e.rel for e in files if re_find("\\.[pg]ch$", e.rel)]
    if pch:
        fail("precompiled headers in output do not relocate: " + " ".join(pch[:3]))
    return [e for e in h.walk(b.out) if e.kind == "file"]


# installed copies of source scripts have the path of the build's interpreter, from prepare. The
# original of each is in the ledger under the hash of what prepare wrote
def _undo_shebangs(h, b):
    ledger = b.top + "/shebangs"
    if not _exists(h, ledger):
        return
    small = [e.path for e in h.walk(b.out) if e.kind == "file" and e.size <= 1023 * 1024]
    for f in h.search(small, pattern="^#! ?/nix/store/"):
        orig = "%s/%s" % (ledger, h.hash_file(f))
        if _exists(h, orig):
            h.write(f, h.read(orig))


def _relocate(h, b, files):
    if b.platform["binfmt"] != "elf" or b.spec.get("prebuilt") == True:
        fail("not in this spike: %s, prebuilt" % b.platform["binfmt"])
    if b.spec["debug"]:
        debug.split(h, b, files)
    launchers.main(h, b)
    deny = []
    if b.platform["cross"]:
        deny = [a for d in b.build_dependencies if d not in b.dependencies for a in ["--deny", d]]
    if b.spec.get("prebuilt") != "ldso":
        h.run(["reloc-fixup", b.out, "--dest", b.dest] + deny)


# the prefix as `<var>/../..`, relative to the file that names it
def _relative_text(h, b, files, var):
    for f in h.search(files, text=b.out):
        up = "/".join([".."] * f[len(b.out) + 1 :].count("/"))
        h.write(f, h.read(f).replace(b.out, "${%s}/%s" % (var, up)))


# foo-config and other sh scripts: the prefix from $0
def _relative_scripts(h, b):
    if not _exists(h, b.out + "/bin"):
        return
    scripts = [e.path for e in h.walk(b.out + "/bin", depth=1) if e.kind == "file"]
    bare = lambda l: l.replace('"', "").replace("'", "")
    own = "prefix=" + b.out
    from_0 = 'prefix=$(cd "$(dirname "$0")/.." && pwd -P)'
    for f in h.search(scripts, text=b.out):
        lines = h.read(f).removesuffix("\n").split("\n")
        if not re_find("^#!.*sh$", lines[0]) or not any([bare(l) == own for l in lines]):
            continue
        new = [from_0 if bare(l) == own else l.replace(b.out, "${prefix}") for l in lines]
        h.write(f, "\n".join(new))
        h.log("script", "bin/%s: prefix from $0" % paths.basename(f))


# absolute links become relative to their place in the store, none may dangle
def _relative_links(h, b):
    for l in [e for e in h.walk(b.out) if e.kind == "link"]:
        at = b.dest + "/" + l.rel
        if l.target.startswith(b.out + "/"):
            target = b.dest + l.target[len(b.out) :]
        elif l.target.startswith("/"):
            target = paths.normal(l.target)
        else:
            target = paths.normal(paths.dirname(at) + "/" + l.target)
        if not target.startswith(b.store + "/"):
            fail("symlink %s -> %s leaves the store" % (l.rel, l.target))
        if l.target.startswith("/"):
            h.link(paths.relative_link(at, target), l.path)
        here = b.out + target[len(b.dest) :] if target.startswith(b.dest + "/") else target
        if not h.stat(here):
            fail("symlink %s -> %s dangles" % (l.rel, l.target))


# prefix -> store. What still names the prefix is an error
def _to_store(h, b, files):
    h.set_mode([b.out], "u+rwX", recursive=True)
    pc = [f.path for f in files if f.rel.endswith(".pc")]
    _relative_text(h, b, pc, "pcfiledir")
    cmake = [f.path for f in files if f.rel.endswith(".cmake")]
    _relative_text(h, b, cmake, "CMAKE_CURRENT_LIST_DIR")
    man = h.search([f.path for f in files if f.rel.startswith("share/man/")], text=b.out)
    for f in man:
        h.write(f, h.read(f).replace(b.out, "/usr"))
    if man:
        h.log("man", "%d pages named the prefix, now /usr" % len(man))
    _relative_scripts(h, b)
    _relative_links(h, b)
    left = h.search([e.path for e in h.walk(b.out) if e.kind == "file"], text=b.out)
    if left:
        names = [f[len(b.out) + 1 :] for f in left[:10]]
        fail("not relocatable: %d files name the install prefix: %s" % (len(left), ", ".join(names)))
    h.move(b.out, b.dest)


# the program prints its version, in place and from a copy of the closure under another root
def _version_check(h, b):
    tests = b.spec.get("tests") or {}
    bins = _bins(h, b, b.dest)
    line = tests.get("version")
    if line == None:
        line = bool(bins)
    if line == False or b.platform["cross"] and not b.tests_run:
        return
    words = ["--version"] if line == True else line.split(" ")
    cmd = words if words[0] in bins else bins[:1] + words
    want = re_sub("-r[0-9]+$", "", b.spec["version"])
    audit_out = b.top + "/dlaudit.txt"
    audit = []
    if b.platform["dlaudit"]:
        audit = [
            "LD_AUDIT=" + b.platform["dlaudit"],
            "DLAUDIT_OUT=" + audit_out,
            "GLIBC_TUNABLES=glibc.rtld.optional_static_tls=0x10000",
        ]

    def check(root):
        h.remove(audit_out)
        argv = ["env", "-i", "HOME=" + b.top] + audit + [root + "/bin/" + cmd[0]] + cmd[1:]
        r = h.try_run(argv, cwd="/")
        if r.code != 0 or want not in r.out + r.err:
            what = (" ".join(cmd), want, r.code, r.out, r.err)
            fail("version check: `%s` did not print %s (exit %d)\n%s%s" % what)
        if _exists(h, audit_out):
            opened = paths.unique(h.read(audit_out).splitlines())
            missed = [l for l in opened if l not in (tests.get("dlopen") or [])]
            if missed:
                fail("version check: dlopens %s, not in the closure" % ", ".join(missed))

    check(b.dest)
    root = b.top + "/relocated"
    h.mkdir(root)
    for d in paths.unique(b.roots + [paths.dirname(b.platform["launch"], 2)]):
        h.link(d, root + "/" + paths.basename(d))
    h.copy(b.dest, root)
    check(root + "/" + paths.basename(b.dest))
    h.remove(root)
    h.log("version", "%s -> %s" % (" ".join(cmd), want))


def finish(h, b):
    _install_map(h, b)
    if not _exists(h, b.out):
        fail("nothing was installed into $out")
    for n in _bins(h, b, b.out):
        if not _exists(h, "%s/bin/%s" % (b.out, n)):
            fail("bin/%s missing in output" % n)
    h.set_mode([b.out], "u+rwX", recursive=True)
    files = _prune(h, b)
    for d in ["lib64", "sbin"]:
        if _exists(h, b.out + "/" + d):
            fail("%s/ in output: install into lib/ and bin/" % d)
    _undo_shebangs(h, b)
    h.mkdir(b.outputs["debug"])
    _relocate(h, b, files)
    exports.write(h, b)
    _to_store(h, b, files)
    _version_check(h, b)
