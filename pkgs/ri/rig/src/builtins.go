package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"math"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/BurntSushi/toml"
	sjson "go.starlark.net/lib/json"
	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
)

func fromJSON(s string) (starlark.Value, error) {
	return starlark.Call(&starlark.Thread{}, sjson.Module.Members["decode"], starlark.Tuple{starlark.String(s)}, nil)
}

// toJSON keeps the order of dict keys (lib/json sorts them): the text is part of derivations
func toJSON(b *bytes.Buffer, v starlark.Value) error {
	switch v := v.(type) {
	case starlark.NoneType:
		b.WriteString("null")
	case starlark.Bool:
		fmt.Fprint(b, bool(v))
	case starlark.Int:
		b.WriteString(v.String())
	case starlark.Float:
		if f := float64(v); math.IsNaN(f) || math.IsInf(f, 0) {
			return fmt.Errorf("json: JSON has no %s", v)
		}
		b.WriteString(v.String())
	case starlark.String:
		// the encoder puts U+FFFD in place of other bytes, without an error
		if !utf8.ValidString(string(v)) {
			return fmt.Errorf("json: the string %s is no UTF-8", v)
		}
		enc := json.NewEncoder(b)
		enc.SetEscapeHTML(false)
		if err := enc.Encode(string(v)); err != nil {
			return err
		}
		b.Truncate(b.Len() - 1)
	case starlark.IterableMapping:
		b.WriteByte('{')
		for i, kv := range v.Items() {
			if _, ok := kv[0].(starlark.String); !ok {
				return fmt.Errorf("json: key is %s, want string", kv[0].Type())
			}
			if i > 0 {
				b.WriteByte(',')
			}
			if err := toJSON(b, kv[0]); err != nil {
				return err
			}
			b.WriteByte(':')
			if err := toJSON(b, kv[1]); err != nil {
				return err
			}
		}
		b.WriteByte('}')
	case starlark.Iterable:
		b.WriteByte('[')
		i := 0
		for e := range starlark.Elements(v) {
			if i++; i > 1 {
				b.WriteByte(',')
			}
			if err := toJSON(b, e); err != nil {
				return err
			}
		}
		b.WriteByte(']')
	default:
		return fmt.Errorf("json: cannot write %s", v.Type())
	}
	return nil
}

// fromGo converts what the TOML decoder returns; keys sorted, Go maps have no order
func fromGo(v any) (starlark.Value, error) {
	switch v := v.(type) {
	case string:
		return starlark.String(v), nil
	case bool:
		return starlark.Bool(v), nil
	case int64:
		return starlark.MakeInt64(v), nil
	case float64:
		return starlark.Float(v), nil
	case time.Time:
		return starlark.String(v.Format(time.RFC3339)), nil
	case map[string]any:
		d := starlark.NewDict(len(v))
		for _, k := range slices.Sorted(func(yield func(string) bool) {
			for k := range v {
				if !yield(k) {
					return
				}
			}
		}) {
			e, err := fromGo(v[k])
			if err != nil {
				return nil, err
			}
			d.SetKey(starlark.String(k), e)
		}
		return d, nil
	case []map[string]any:
		l := make([]any, len(v))
		for i := range v {
			l[i] = v[i]
		}
		return fromGo(l)
	case []any:
		out := make([]starlark.Value, len(v))
		for i, e := range v {
			var err error
			if out[i], err = fromGo(e); err != nil {
				return nil, err
			}
		}
		return starlark.NewList(out), nil
	}
	return nil, fmt.Errorf("toml: %T", v)
}

type builtin = func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error)

var none = starlark.None

func one(name string, f func(t *starlark.Thread, s string) (starlark.Value, error)) builtin {
	return func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var s string
		if err := starlark.UnpackPositionalArgs(name, args, kw, 1, &s); err != nil {
			return nil, err
		}
		v, err := f(t, s)
		if err != nil {
			return nil, err
		}
		return v, nil
	}
}

var regexps sync.Map

func compile(p string) (*regexp.Regexp, error) {
	if r, ok := regexps.Load(p); ok {
		return r.(*regexp.Regexp), nil
	}
	r, err := regexp.Compile(p)
	if err == nil {
		regexps.Store(p, r)
	}
	return r, err
}

func bGlob(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var pattern string
	var dirs bool
	if err := starlark.UnpackArgs("glob", args, kw, "pattern", &pattern, "dirs?", &dirs); err != nil {
		return nil, err
	}
	st := stateOf(t)
	// ** is any depth: walk from the fixed prefix, match the rest as a regexp
	abs := path.Clean(filepath.ToSlash(st.abs(pattern)))
	root := abs
	if i := strings.IndexAny(abs, "*?["); i >= 0 {
		root = filepath.Dir(abs[:i] + "x")
	}
	re := regexp.QuoteMeta(abs)
	re = strings.NewReplacer(`/\*\*/`, `/(?:.*/)?`, `\*\*`, `.*`, `\*`, `[^/]*`, `\?`, `[^/]`).Replace(re)
	r, err := compile("^" + re + "$")
	if err != nil {
		return nil, err
	}
	var hits []string
	err = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if p == root && errors.Is(err, fs.ErrNotExist) {
				return nil
			}
			return err
		}
		if d.IsDir() == dirs && r.MatchString(p) {
			hits = append(hits, p)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	slices.Sort(hits)
	out := make([]starlark.Value, len(hits))
	for i, h := range hits {
		if !filepath.IsAbs(pattern) {
			h, _ = filepath.Rel(st.cwd, h)
		}
		out[i] = starlark.String(h)
	}
	return starlark.NewList(out), nil
}

// par(f, items): f on each item, results in the order of the items. f, the items and the globals
// of the file are frozen, so a shared list or dict that f changes is an error and not a race
func bPar(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var f starlark.Callable
	var items starlark.Iterable
	n := runtime.NumCPU()
	if err := starlark.UnpackArgs("par", args, kw, "f", &f, "items", &items, "jobs?", &n); err != nil {
		return nil, err
	}
	if err := recursion(t, f); err != nil {
		return nil, err
	}
	f.Freeze()
	items.Freeze()
	// Freeze of a function leaves the globals of its file as they are
	if fn, ok := f.(*starlark.Function); ok {
		fn.Globals().Freeze()
	}
	var in []starlark.Value
	for v := range starlark.Elements(items) {
		in = append(in, v)
	}
	out, errs := make([]starlark.Value, len(in)), make([]error, len(in))
	sem := make(chan struct{}, max(n, 1))
	var wg sync.WaitGroup
	for i, v := range in {
		sem <- struct{}{}
		wg.Go(func() {
			defer func() { <-sem }()
			th := newThread(fork(t))
			out[i], errs[i] = starlark.Call(th, f, starlark.Tuple{v}, nil)
		})
	}
	wg.Wait()
	for _, err := range errs {
		if err != nil {
			return nil, err
		}
	}
	return starlark.NewList(out), nil
}

// closure(roots, next, key = None): the roots and all that next(item) gives for them, first in, first
// out. key(item) says what is the same item; the first one of them stays, and next sees it once
func bClosure(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var roots starlark.Iterable
	var next starlark.Callable
	var key starlark.Value = none
	if err := starlark.UnpackArgs("closure", args, kw, "roots", &roots, "next", &next, "key?", &key); err != nil {
		return nil, err
	}
	if _, ok := key.(starlark.Callable); !ok && key != none {
		return nil, fmt.Errorf("closure: key is a %s, want a function", key.Type())
	}
	var items []starlark.Value
	seen := starlark.NewDict(0)
	add := func(list starlark.Iterable) error {
		// a copy: key can change the list
		for _, v := range slices.Collect(starlark.Elements(list)) {
			k := v
			if key != none {
				var err error
				if k, err = starlark.Call(t, key, starlark.Tuple{v}, nil); err != nil {
					return err
				}
			}
			if _, had, err := seen.Get(k); err != nil {
				return fmt.Errorf("closure: %w: key(item) must give a string, a number or a tuple of them", err)
			} else if had {
				continue
			}
			if err := seen.SetKey(k, none); err != nil {
				return err
			}
			items = append(items, v)
		}
		return nil
	}
	if err := add(roots); err != nil {
		return nil, err
	}
	for i := 0; i < len(items); i++ {
		v, err := starlark.Call(t, next, starlark.Tuple{items[i]}, nil)
		if err != nil {
			return nil, err
		}
		list, ok := v.(starlark.Iterable)
		if !ok {
			return nil, fmt.Errorf("closure: next gave a %s for %s, want a list", v.Type(), items[i])
		}
		if err := add(list); err != nil {
			return nil, err
		}
	}
	return starlark.NewList(items), nil
}

// attempt(f, *args): struct(ok, value, error). Starlark has no exceptions; this is the only catch
func bAttempt(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	if len(args) == 0 {
		return nil, errors.New("attempt: want a function")
	}
	v, err := starlark.Call(t, args[0], args[1:], kw)
	msg := ""
	if err != nil {
		v, msg = none, err.Error()
	}
	return starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
		"ok": starlark.Bool(err == nil), "value": v, "error": starlark.String(msg),
	}), nil
}

func universe() starlark.StringDict {
	u := starlark.StringDict{"struct": starlark.NewBuiltin("struct", starlarkstruct.Make)}
	def := func(name string, f builtin) { u[name] = starlark.NewBuiltin(name, f) }
	def("sh", bSh)
	def("sh_out", bShOut)
	def("sh_ok", bShOk)
	def("sh_result", bShResult)
	def("sh_phase", bShPhase)
	def("scoped", bScoped)
	// stdin(): the text before the | of the shell text that called this function
	def("stdin", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		if err := starlark.UnpackArgs("stdin", args, kw); err != nil {
			return nil, err
		}
		s, err := ctxOf(t).io.in.read()
		return starlark.String(s), err
	})
	// set_build(c): shell text gives c to each function whose first parameter is `c`. For main.star
	def("set_build", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		return none, starlark.UnpackArgs("set_build", args, kw, "c", &ctxOf(t).build)
	})
	def("glob", bGlob)
	def("par", bPar)
	def("attempt", bAttempt)
	def("closure", bClosure)
	def("cd", one("cd", func(t *starlark.Thread, p string) (starlark.Value, error) {
		st, err := changing(t)
		if err != nil {
			return nil, fmt.Errorf("cd: %w", err)
		}
		return none, st.chdir(p)
	}))
	def("getenv", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var name string
		var dflt starlark.Value
		if err := starlark.UnpackArgs("getenv", args, kw, "name", &name, "default?", &dflt); err != nil {
			return nil, err
		}
		if name == "PWD" {
			return starlark.String(stateOf(t).cwd), nil
		}
		if v, ok := stateOf(t).env[name]; ok {
			return starlark.String(v), nil
		}
		if dflt == nil {
			return nil, fmt.Errorf("%s is not set", name)
		}
		return dflt, nil
	})
	def("setenv", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		if len(args) > 0 {
			return nil, errors.New("setenv: write setenv(NAME = value)")
		}
		st, err := changing(t)
		if err != nil {
			return nil, fmt.Errorf("setenv: %w", err)
		}
		for _, k := range kw {
			name := string(k[0].(starlark.String))
			s, err := scalar(k[1])
			if err == nil {
				err = st.set(name, s)
			}
			if err != nil {
				return nil, fmt.Errorf("setenv: %s: %w", name, err)
			}
		}
		return none, nil
	})
	def("unsetenv", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		if len(kw) > 0 || len(args) == 0 {
			return nil, errors.New("unsetenv: want names")
		}
		st, err := changing(t)
		if err != nil {
			return nil, fmt.Errorf("unsetenv: %w", err)
		}
		for _, a := range args {
			n, ok := starlark.AsString(a)
			if !ok || n == "PWD" {
				return nil, fmt.Errorf("unsetenv: %s cannot be removed", a)
			}
			delete(st.env, n)
		}
		return none, nil
	})
	def("which", one("which", func(t *starlark.Thread, n string) (starlark.Value, error) {
		p, err := stateOf(t).look(n)
		if err != nil {
			return none, nil
		}
		return starlark.String(p), nil
	}))
	// beside(name): the path of what is beside the file that calls it, for data that comes with a module
	def("beside", one("beside", func(t *starlark.Thread, n string) (starlark.Value, error) {
		f := callerOf(t)
		if f == nil || !filepath.IsAbs(f.Position().Filename()) {
			return nil, errors.New("beside: this text is in no file")
		}
		if filepath.IsAbs(n) {
			return nil, fmt.Errorf("beside: %s is not relative", n)
		}
		p := filepath.Join(filepath.Dir(f.Position().Filename()), n)
		if _, err := os.Stat(p); err != nil {
			return nil, fmt.Errorf("beside: %w", err)
		}
		return starlark.String(filepath.ToSlash(p)), nil
	}))
	def("rig_exe", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		if err := starlark.UnpackArgs("rig_exe", args, kw); err != nil {
			return nil, err
		}
		p, err := os.Executable()
		return starlark.String(filepath.ToSlash(p)), err
	})
	def("read", one("read", func(t *starlark.Thread, p string) (starlark.Value, error) {
		b, err := os.ReadFile(stateOf(t).abs(p))
		return starlark.String(b), err
	}))
	def("write", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var path, text string
		if err := starlark.UnpackArgs("write", args, kw, "path", &path, "text", &text); err != nil {
			return nil, err
		}
		return none, os.WriteFile(stateOf(t).abs(path), []byte(text), 0o644)
	})
	def("exists", one("exists", func(t *starlark.Thread, p string) (starlark.Value, error) {
		_, err := os.Stat(stateOf(t).abs(p))
		return starlark.Bool(err == nil), nil
	}))
	def("mkdir", one("mkdir", func(t *starlark.Thread, p string) (starlark.Value, error) {
		return none, os.MkdirAll(stateOf(t).abs(p), 0o755)
	}))
	def("log", one("log", func(t *starlark.Thread, s string) (starlark.Value, error) {
		fmt.Fprintln(ctxOf(t).io.err, s)
		return none, nil
	}))
	def("from_json", one("from_json", func(t *starlark.Thread, s string) (starlark.Value, error) { return fromJSON(s) }))
	def("from_toml", one("from_toml", func(t *starlark.Thread, s string) (starlark.Value, error) {
		var m map[string]any
		if _, err := toml.Decode(s, &m); err != nil {
			return nil, err
		}
		return fromGo(m)
	}))
	def("to_json", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var v starlark.Value
		indent := 0
		if err := starlark.UnpackArgs("to_json", args, kw, "value", &v, "indent?", &indent); err != nil {
			return nil, err
		}
		var buf, pretty bytes.Buffer
		if err := toJSON(&buf, v); err != nil {
			return nil, err
		}
		if indent == 0 {
			return starlark.String(buf.String()), nil
		}
		err := json.Indent(&pretty, buf.Bytes(), "", strings.Repeat(" ", indent))
		return starlark.String(pretty.String()), err
	})
	def("sha256", one("sha256", func(t *starlark.Thread, s string) (starlark.Value, error) {
		h := sha256.Sum256([]byte(s))
		return starlark.String(hex.EncodeToString(h[:])), nil
	}))
	def("base64_to_hex", one("base64_to_hex", func(t *starlark.Thread, s string) (starlark.Value, error) {
		b, err := base64.StdEncoding.DecodeString(s)
		return starlark.String(hex.EncodeToString(b)), err
	}))
	// re_sub(pattern, repl, text), re_find(pattern, text) -> groups of the first match or None
	def("re_sub", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var p, repl, s string
		if err := starlark.UnpackArgs("re_sub", args, kw, "pattern", &p, "repl", &repl, "text", &s); err != nil {
			return nil, err
		}
		r, err := compile(p)
		if err != nil {
			return nil, err
		}
		return starlark.String(r.ReplaceAllString(s, repl)), nil
	})
	def("re_find", func(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var p, s string
		if err := starlark.UnpackArgs("re_find", args, kw, "pattern", &p, "text", &s); err != nil {
			return nil, err
		}
		r, err := compile(p)
		if err != nil {
			return nil, err
		}
		m := r.FindStringSubmatch(s)
		if m == nil {
			return none, nil
		}
		out := make(starlark.Tuple, len(m))
		for i := range m {
			out[i] = starlark.String(m[i])
		}
		return out, nil
	})
	hostif(def)
	return u
}
