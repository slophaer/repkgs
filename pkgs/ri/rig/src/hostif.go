package main

// Spike: the functions of the host interface that rig lacks. See spike/host-interface/README.md

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"

	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
)

func entry(p, rel string, fi fs.FileInfo) (starlark.Value, error) {
	kind, target := "other", ""
	switch m := fi.Mode(); {
	case m.IsRegular():
		kind = "file"
	case m.IsDir():
		kind = "dir"
	case m&fs.ModeSymlink != 0:
		kind = "link"
		var err error
		if target, err = os.Readlink(p); err != nil {
			return nil, err
		}
	}
	return starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
		"path": starlark.String(p), "rel": starlark.String(rel), "kind": starlark.String(kind),
		"size": starlark.MakeInt64(fi.Size()), "mode": starlark.MakeInt(int(fi.Mode().Perm())),
		"mtime": starlark.MakeInt64(fi.ModTime().Unix()), "target": starlark.String(target),
	}), nil
}

// walk(dir, depth = 0): each entry below dir, in the order of the names, a folder before its content.
// Links are entries and not followed. What cannot be read is an error. depth 0: no limit
func bWalk(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var dir string
	depth := 0
	if err := starlark.UnpackArgs("walk", args, kw, "dir", &dir, "depth?", &depth); err != nil {
		return nil, err
	}
	root := filepath.Clean(stateOf(t).abs(dir))
	if fi, err := os.Stat(root); err != nil {
		return nil, fmt.Errorf("walk: %w", err)
	} else if !fi.IsDir() {
		return nil, fmt.Errorf("walk: %s is no directory", dir)
	}
	var out []starlark.Value
	// the / makes WalkDir follow root itself when it is a link
	err := filepath.WalkDir(root+"/", func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		p = filepath.Clean(p)
		if p == root {
			return nil
		}
		fi, err := d.Info()
		if err != nil {
			return err
		}
		rel := strings.TrimPrefix(p, strings.TrimSuffix(root, "/")+"/")
		e, err := entry(p, rel, fi)
		if err != nil {
			return err
		}
		out = append(out, e)
		if d.IsDir() && depth > 0 && strings.Count(rel, "/")+1 >= depth {
			return fs.SkipDir
		}
		return nil
	})
	if err != nil {
		return nil, fmt.Errorf("walk: %w", err)
	}
	return starlark.NewList(out), nil
}

// search(files, text = …) or search(files, pattern = …): the files that contain it, in the given order.
// A file that cannot be read is an error, and never "not found"
func bSearch(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var files starlark.Iterable
	var text, pattern string
	if err := starlark.UnpackArgs("search", args, kw, "files", &files, "text?", &text, "pattern?", &pattern); err != nil {
		return nil, err
	}
	if (text == "") == (pattern == "") {
		return nil, errors.New("search: want text or pattern, one of them and not empty")
	}
	match := func(b []byte) bool { return bytes.Contains(b, []byte(text)) }
	if pattern != "" {
		r, err := compile("(?m)" + pattern)
		if err != nil {
			return nil, err
		}
		match = r.Match
	}
	var names []string
	for v := range starlark.Elements(files) {
		s, ok := starlark.AsString(v)
		if !ok {
			return nil, fmt.Errorf("search: %s is no path", v)
		}
		names = append(names, s)
	}
	st := stateOf(t)
	hit, errs := make([]bool, len(names)), make([]error, len(names))
	sem := make(chan struct{}, runtime.NumCPU())
	var wg sync.WaitGroup
	for i, n := range names {
		sem <- struct{}{}
		wg.Go(func() {
			defer func() { <-sem }()
			b, err := os.ReadFile(st.abs(n))
			hit[i], errs[i] = err == nil && match(b), err
		})
	}
	wg.Wait()
	out := []starlark.Value{}
	for i, n := range names {
		if errs[i] != nil {
			return nil, fmt.Errorf("search: %w", errs[i])
		}
		if hit[i] {
			out = append(out, starlark.String(n))
		}
	}
	return starlark.NewList(out), nil
}

func hostif(def func(string, builtin)) {
	def("walk", bWalk)
	def("search", bSearch)
	def("cmd", bCmd)
	// stat(path, follow = False): what walk gives for one path, or None when nothing is there
	def("stat", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var p string
		var follow bool
		if err := starlark.UnpackArgs("stat", args, kw, "path", &p, "follow?", &follow); err != nil {
			return nil, err
		}
		abs, get := stateOf(t).abs(p), os.Lstat
		if follow {
			get = os.Stat
		}
		fi, err := get(abs)
		if errors.Is(err, fs.ErrNotExist) {
			return none, nil
		} else if err != nil {
			return nil, fmt.Errorf("stat: %w", err)
		}
		return entry(abs, p, fi)
	})
	def("real_path", one("real_path", func(t *starlark.Thread, p string) (starlark.Value, error) {
		r, err := filepath.EvalSymlinks(stateOf(t).abs(p))
		return starlark.String(r), err
	}))
	// read_start(path, n): the first n bytes, or all when the file has fewer
	def("read_start", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var p string
		var n int
		if err := starlark.UnpackArgs("read_start", args, kw, "path", &p, "n", &n); err != nil {
			return nil, err
		}
		f, err := os.Open(stateOf(t).abs(p))
		if err != nil {
			return nil, err
		}
		defer f.Close()
		b, err := io.ReadAll(io.LimitReader(f, int64(n)))
		return starlark.String(b), err
	})
}
