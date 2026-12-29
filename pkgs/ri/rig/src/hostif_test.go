package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func hostifRun(t *testing.T, dir, text string) error {
	t.Helper()
	l := newLoader(&state{cwd: dir, env: map[string]string{}})
	return l.script("-c", &text)
}

func TestHostif(t *testing.T) {
	d := t.TempDir()
	os.MkdirAll(filepath.Join(d, "t/sub"), 0o755)
	os.WriteFile(filepath.Join(d, "t/b"), []byte("x\n#! /bin/sh\n"), 0o755)
	os.WriteFile(filepath.Join(d, "t/sub/a"), []byte("\xff the/prefix"), 0o644)
	os.Symlink("sub/none", filepath.Join(d, "t/link"))
	if err := hostifRun(t, d, `
def eq(a, b):
    if a != b: fail("%s != %s" % (a, b))
w = walk("t")
eq([(e.rel, e.kind) for e in w], [("b", "file"), ("link", "link"), ("sub", "dir"), ("sub/a", "file")])
eq(w[1].target, "sub/none")
eq([e.rel for e in walk("t", depth = 1)], ["b", "link", "sub"])
f = [e.path for e in w if e.kind == "file"]
eq(search(f, text = "the/prefix"), [f[1]])
eq(search(f, pattern = "^#! ?/bin/"), [f[0]])
eq(search(f, text = "nowhere"), [])
eq(stat("none"), None)
eq(stat("t/link").kind, "link")
eq(stat("t/link", follow = True), None)
eq(read_start("t/b", 1), "x")
`); err != nil {
		t.Fatal(err)
	}
	for text, want := range map[string]string{
		`search(["t/none"], text = "x")`: "no such file",
		`search(["t"], text = "")`:       "one of them",
		`walk("t/none")`:                 "no such file",
	} {
		if err := hostifRun(t, d, text); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: %v, want %q", text, err, want)
		}
	}
	if os.Geteuid() != 0 {
		os.Chmod(filepath.Join(d, "t/sub/a"), 0o100)
		if err := hostifRun(t, d, `search(["t/sub/a"], text = "x")`); err == nil {
			t.Error("search takes an unreadable file for no match")
		}
	}
}
