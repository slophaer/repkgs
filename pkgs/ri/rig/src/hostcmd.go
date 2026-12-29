package main

// Spike: a command as a value, with | for a pipe. `cmd("tar", "-c", d) | cmd("zstd")`

import (
	"errors"
	"fmt"
	"strings"

	"go.starlark.net/starlark"
	"go.starlark.net/syntax"
)

type command_ struct{ stages []starlark.Tuple }

var (
	_ starlark.HasBinary = (*command_)(nil)
	_ starlark.HasAttrs  = (*command_)(nil)
)

func (c *command_) String() string {
	var out []string
	for _, s := range c.stages {
		var words []string
		for _, w := range s {
			words = append(words, string(w.(starlark.String)))
		}
		out = append(out, strings.Join(words, " "))
	}
	return strings.Join(out, " | ")
}
func (c *command_) Type() string          { return "command" }
func (c *command_) Freeze()               {}
func (c *command_) Truth() starlark.Bool  { return true }
func (c *command_) Hash() (uint32, error) { return 0, errors.New("unhashable: command") }

func (c *command_) Binary(op syntax.Token, y starlark.Value, side starlark.Side) (starlark.Value, error) {
	o, ok := y.(*command_)
	if op != syntax.PIPE || !ok {
		return nil, nil // Starlark makes the error
	}
	if side == starlark.Right {
		c, o = o, c
	}
	return &command_{append(append([]starlark.Tuple{}, c.stages...), o.stages...)}, nil
}

func (c *command_) AttrNames() []string { return []string{"stages"} }
func (c *command_) Attr(n string) (starlark.Value, error) {
	if n != "stages" {
		return nil, nil
	}
	out := make([]starlark.Value, len(c.stages))
	for i, s := range c.stages {
		out[i] = s
	}
	return starlark.NewList(out), nil
}

// cmd(program, args…): nothing runs yet. A list between the args is an error, so write *list
func bCmd(_ *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	if len(args) == 0 || len(kw) > 0 {
		return nil, errors.New("cmd: want a program and its arguments")
	}
	words := make(starlark.Tuple, len(args))
	for i, a := range args {
		s, err := scalar(a)
		if err != nil {
			return nil, fmt.Errorf("cmd: argument %d: %w", i, err)
		}
		words[i] = starlark.String(s)
	}
	return &command_{[]starlark.Tuple{words}}, nil
}
