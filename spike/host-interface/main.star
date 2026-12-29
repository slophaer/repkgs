# rig main.star BUILD.json: the build record from builder/prepare.nu, then finish
load("./finish.star", "finish")
load("./host.star", "host")


def main():
    r = from_json(read(args[0]))
    c, a = r["ctx"], r["attrs"]
    b = struct(
        out=c["out"],
        dest=c["dest"],
        store=r["store"],
        top=r["top"],
        njobs=c["njobs"],
        deps=c["deps"],
        roots=c["roots"],
        platform=c["platform"],
        tests_run=c["testsRun"],
        spec=c["spec"],
        outputs=a["outputs"],
        dependencies=a["dependencies"],
        build_dependencies=a["buildDependencies"],
    )
    finish(host, b)
