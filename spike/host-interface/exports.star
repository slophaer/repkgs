# Port of what finish needs of builder/exports.nu
load("./paths.star", "paths")

_CPUS = "x86_64|aarch64|riscv64|loongarch64|powerpc64le"


def exports_file(root):
    return root + "/nix-support/exports.json"


def exports_of(h, p):
    e = {}
    if h.stat(exports_file(p), follow=True):
        e = from_json(h.read(exports_file(p)))

    def expand(s):
        return s.replace("{root}", p).replace("{store}", paths.dirname(p))

    def field(name, rels):
        v = e.get(name)
        return [d for d in rels if h.stat(p + "/" + d, follow=True)] if v == None else v

    name = e.get("name") or re_sub("-(%s)-[\\w-]+$" % _CPUS, "", paths.basename(p)[33:])
    return dict(
        name=name,
        includeDirs=field("includeDirs", ["include"]),
        libDirs=field("libDirs", ["lib"]),
        libs=e.get("libs") or [],
        pkgconfigDirs=field("pkgconfigDirs", ["lib/pkgconfig", "share/pkgconfig"]),
        aclocalDirs=field("aclocalDirs", ["share/aclocal"]),
        env={k: expand(v) for k, v in (e.get("env") or {}).items()},
        propagate=e.get("propagate") or [],
        dllDirs=[expand(d) for d in e.get("dllDirs") or []],
    )


# the <name> of each library that a program can link
def _linkable(h, b):
    ext = b.platform["ext"].get("import") or b.platform["ext"]["shared"]
    lib = b.out + "/lib"
    if not h.stat(lib, follow=True):
        return []
    names = [e.rel for e in h.walk(lib, depth=1)]
    return [n[3 : -len(ext)] for n in names if n.startswith("lib") and n.endswith(ext)]


# dependencies that our .pc files and cmake configs name
def _required(h, b, own):
    wanted = []
    for d in own["pkgconfigDirs"]:
        for f in h.files("%s/%s/*.pc" % (b.out, d)):
            for line in h.read(f).split("\n"):
                m = re_find("^Requires(?:\\.private)?:[ \\t]*(.*)", line)
                names = re_sub("[,\\s]+", " ", m[1]).split(" ") if m else []
                wanted += [n.lower() + ".pc" for n in names if re_find("^[A-Za-z_][\\w.+-]*$", n)]
    if h.stat(b.out + "/lib/cmake"):
        for f in h.files(b.out + "/lib/cmake/**/*.cmake"):
            for part in h.read(f).split("find_dependency")[1:]:
                m = re_find("^\\s*\\(\\s*([\\w-]+)", part)
                wanted += [m[1].lower()] if m else []
    if not wanted:
        return []
    out = []
    for root in [d["root"] for d in b.deps if d["root"] != b.out]:
        for e in h.walk(root, depth=3):
            parts = e.rel.split("/")
            if len(parts) != 3 or parts[2].lower() not in wanted:
                continue
            if parts[1] == "cmake" or parts[1] == "pkgconfig" and parts[2].endswith(".pc"):
                out.append(root)
    return sorted(set(out))


# paths as the templates that launch expands
def storerel(b, p):
    return p.replace(b.out, "{root}").replace(b.store, "{store}")


def write_exports(h, b):
    given = b.spec.get("exports")
    if given == False:
        given = dict(includeDirs=[], libDirs=[], libs=[], pkgconfigDirs=[], aclocalDirs=[])
    e = exports_of(h, b.out) | dict(libs=_linkable(h, b)) | (given or {})
    e["name"] = b.spec["name"]
    e["propagate"] = paths.unique(e["propagate"] + _required(h, b, e))
    if e["dllDirs"]:
        e["dllDirs"] = [storerel(b, d) for d in e["dllDirs"]]
    else:
        e.pop("dllDirs")
    h.mkdir(b.out + "/nix-support")
    h.write(exports_file(b.out), to_json(e, indent=2))
    h.log("exports", to_json(e))


exports = struct(of=exports_of, write=write_exports, storerel=storerel)
