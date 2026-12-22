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

var cancelled = errors.New("отменено")
var closed = errors.New("Доступ к папке не подтверждён. Запуск отменён.")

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

func location(root, path string) string {
	if !filepath.IsAbs(path) {
		return "неизвестно"
	}
	resolved, e := filepath.EvalSymlinks(path)
	if e != nil {
		if os.IsNotExist(e) {
			return "путь не найден"
		}
		return "нет доступа"
	}
	base, e := filepath.EvalSymlinks(root)
	if e != nil {
		return "нет доступа"
	}
	rel, e := filepath.Rel(base, resolved)
	if e != nil || !filepath.IsLocal(rel) {
		return "вне папки"
	}
	return "внутри папки"
}

func main() {
	if err := start(os.Args[1:]); err != nil && !errors.Is(err, cancelled) {
		fmt.Fprintln(os.Stderr, err)
		displayError(err.Error())
		os.Exit(1)
	}
}
