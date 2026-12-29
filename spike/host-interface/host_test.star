# rig --path . host_test.star, in an empty folder
load("./host.star", h="host")
load("./paths.star", "paths")


def eq(a, b):
    if a != b:
        fail("%r != %r" % (a, b))


def fails(f, *args):
    if attempt(f, *args).ok:
        fail("no failure: %s" % str(args))


def pipes():
    say = lambda text: h.cmd("sh", "-c", text)
    eq(h.output(h.cmd("printf", "%s\n", "b", "a b", "a") | h.cmd("sort") | h.cmd("tail", "-n1")), "b")
    eq(h.output(h.cmd("sort") | h.cmd("head", "-n1"), stdin="z\ny\n"), "y")
    # the three places where a shell or nu goes on
    fails(h.output, say("echo a; exit 3") | h.cmd("cat"))
    fails(h.run, h.cmd("true") | say("exit 4") | h.cmd("cat"))
    fails(h.output, h.cmd("no-such-program") | h.cmd("cat"))
    r = h.try_run(say("echo a; exit 3") | h.cmd("cat"))
    eq((r.code, r.out), (3, "a\n"))
    # a reader that has enough is no failure
    eq(h.output(h.cmd("yes") | h.cmd("head", "-n1")), "y")
    # words are never shell text, and nothing runs before run
    eq(h.output(h.cmd("printf", "%s", "a | b; $x *") | h.cmd("cat")), "a | b; $x *")
    eq(str(h.cmd("touch", "made") | h.cmd("cat")), "touch made | cat")
    eq(h.stat("made"), None)
    fails(lambda: h.cmd("a") | ["b"])
    fails(h.cmd, "a", ["b"])


def main():
    pipes()
    h.run(["sh", "-c", 'test "$X" = "a b"'], vars=dict(X="a b"))
    eq(h.output(["cat"], stdin="hi -n %s"), "hi -n %s")
    eq(h.try_run(["sh", "-c", "exit 3"], cwd="/").code, 3)
    fails(h.run, ["false"])
    eq(paths.relative_link("/nix/store/a-x/lib/l", "/nix/store/b-y/lib/m"), "../../b-y/lib/m")
    eq(paths.normal("/a/b/../c/./d"), "/a/c/d")
    h.mkdir("d/e")
    h.write("d/e/f", "x")
    h.set_mode(["d/e/f"], "a-w")
    h.write("d/e/f", "y")
    eq(h.read("d/e/f"), "y")
    h.link("f", "d/e/l")
    h.copy("d", "c")
    eq(h.stat("c/e/l").kind, "link")
    h.link("e", "d/dl")
    h.link("nowhere", "d/dl")
    eq(h.stat("d/dl").target, "nowhere")
    h.remove("c")
    h.remove("c")
    print("ok")
