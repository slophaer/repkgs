# The host interface of the builder, on top of rig. A module gets `h` as an argument and uses nothing
# else, so what it can do is what stands in this file. Every function stops the build when it fails;
# only try_run gives a failure back.


# what: a list of words, or commands joined with |, as cmd("tar", "-c", d) | cmd("zstd"). A failure of
# any of them is a failure of all, but not when a later one had enough input (`head`)
def _call(f, what, cwd, vars, stdin):
    stages = what.stages if type(what) == "command" else [what]
    words = {"w%d_%d" % (i, j): str(w) for i, s in enumerate(stages) for j, w in enumerate(s)}
    text = " | ".join(
        [" ".join(['"$w%d_%d"' % (i, j) for j in range(len(s))]) for i, s in enumerate(stages)]
    )
    if len(stages) == 1:
        text, words, rest = '"$@"', {}, [str(w) for w in stages[0]]
    else:
        rest = []
    if stdin != None:
        text, words = 'printf %s "$rig_in" | ' + text, words | dict(rig_in=stdin)

    def go():
        if cwd:
            cd(cwd)
        for k, v in (vars or {}).items():
            setenv(**{k: v})
        return f(text, *rest, **words)

    return scoped(go)


def run(what, cwd=None, vars=None, stdin=None):
    _call(sh, what, cwd, vars, stdin)


def output(what, cwd=None, vars=None, stdin=None):
    return _call(sh_out, what, cwd, vars, stdin)


# struct(code, out, err)
def try_run(what, cwd=None, vars=None, stdin=None):
    return _call(sh_result, what, cwd, vars, stdin)


# links: "keep" makes the same link again, "follow" copies what it leads to
def copy(src, to, links="keep"):
    if links not in ["keep", "follow"]:
        fail("copy: links = %s" % links)
    flag = "-P" if links == "keep" else "-L"
    sh("cp -r %s -- \"$src\" \"$to\"" % flag, src=src, to=to)


def move(src, to):
    sh('mv -- "$src" "$to"', src=src, to=to)


def remove(path):
    sh('rm -rf -- "$p"', p=path)


def link(target, path):
    sh('ln -sfn -- "$t" "$p"', t=target, p=path)


# change: for example "u+w"
def set_mode(names, change, recursive=False):
    if names:
        sh("chmod %s%s -- \"$@\"" % ("-R " if recursive else "", change), *names)


def _write(path, data):
    s = stat(path)
    if s and s.kind == "file" and not s.mode & 128:
        set_mode([path], "u+w")
    write(path, data)


def _event(e):
    log("@nix " + to_json(e))


def note(kind, text=""):
    _event(dict(action="msg", level=3, msg="%s: %s" % (kind, text)))


def phase(name):
    _event(dict(action="setPhase", phase=name))


def hash_file(path):
    return sha256(read(path))


host = struct(
    cmd=cmd,
    run=run,
    output=output,
    try_run=try_run,
    which=which,
    read=read,
    read_start=read_start,
    write=_write,
    stat=stat,
    real_path=real_path,
    mkdir=mkdir,
    copy=copy,
    move=move,
    remove=remove,
    link=link,
    set_mode=set_mode,
    files=glob,
    walk=walk,
    search=search,
    hash_file=hash_file,
    par=par,
    log=note,
    phase=phase,
)
