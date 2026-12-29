# Names of files as text. No access to anything.


def basename(p):
    return p.rstrip("/").rsplit("/", 1)[-1]


def dirname(p, n=1):
    for _ in range(n):
        p = p.rstrip("/").rsplit("/", 1)[0] or "/"
    return p


# `..` and `.` taken out as text, for an absolute path
def normal(p):
    out = []
    for part in p.split("/"):
        if part == "..":
            out = out[:-1]
        elif part not in ["", "."]:
            out.append(part)
    return "/" + "/".join(out)


# the text of a link at `at` that leads to `to`, both absolute
def relative_link(at, to):
    f, t = at.strip("/").split("/")[:-1], to.strip("/").split("/")
    n = 0
    for i in range(min(len(f), len(t))):
        if f[i] != t[i]:
            break
        n += 1
    return "/".join([".."] * (len(f) - n) + t[n:])


def unique(items):
    return list({i: None for i in items})


paths = struct(
    basename=basename,
    dirname=dirname,
    normal=normal,
    relative_link=relative_link,
    unique=unique,
)
