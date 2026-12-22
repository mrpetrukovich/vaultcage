package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

type state struct {
	ready  bool
	detail string
}
type platform interface {
	inspect() (state, error)
	connect() error
	reveal() error
}

var cancelled = message("cancelled")
var closed = message("The vault is not open. Launch cancelled.")

func ensure(p platform, allowConnect bool) error {
	s, err := p.inspect()
	if err != nil {
		return err
	}
	if !s.ready {
		if !allowConnect {
			return closed
		}
		if err = p.connect(); err != nil {
			return err
		}
	}
	// Recheck identity after the user prompt, including when another process attached the volume.
	s, err = p.inspect()
	if err != nil {
		return err
	}
	if !s.ready {
		return closed
	}
	return nil
}
func run(p platform, statusOnly bool) (string, error) {
	if statusOnly {
		s, err := p.inspect()
		return s.detail, err
	}
	if err := ensure(p, true); err != nil {
		return "", err
	}
	return "", p.reveal()
}

const (
	inside   = "inside the vault"
	outside  = "outside the vault"
	missing  = "path not found"
	noAccess = "no access"
	unknown  = "unknown"
)

func location(root, path string) string {
	if !filepath.IsAbs(path) {
		return unknown
	}
	resolved, e := filepath.EvalSymlinks(path)
	if e != nil {
		if os.IsNotExist(e) {
			return missing
		}
		return noAccess
	}
	base, e := filepath.EvalSymlinks(root)
	if e != nil {
		return noAccess
	}
	rel, e := filepath.Rel(base, resolved)
	if e != nil || !filepath.IsLocal(rel) {
		return outside
	}
	return inside
}

func main() {
	if err := start(os.Args[1:]); err != nil && !errors.Is(err, cancelled) {
		fmt.Fprintln(os.Stderr, err)
		displayError(err.Error())
		os.Exit(1)
	}
}
