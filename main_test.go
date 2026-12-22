package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fake struct {
	steps              []string
	ready              []bool
	unavailableAt      int
	cancelled, failGUI bool
	calls              int
}

func (p *fake) inspect() (state, error) {
	p.steps = append(p.steps, "inspect")
	p.calls++
	if p.calls == p.unavailableAt {
		return state{}, errors.New("mismatch")
	}
	return state{p.ready[p.calls-1], "STATUS"}, nil
}
func (p *fake) connect() error {
	p.steps = append(p.steps, "connect")
	if p.cancelled {
		return cancelled
	}
	return nil
}
func (p *fake) reveal() error {
	p.steps = append(p.steps, "open")
	if p.failGUI {
		return errors.New("GUI unavailable")
	}
	return nil
}
func TestFlow(t *testing.T) {
	for _, tc := range []struct {
		name             string
		p                fake
		statusOnly, fail bool
		sequence         string
	}{
		{"status", fake{ready: []bool{false}}, true, false, "inspect"},
		{"ready", fake{ready: []bool{true, true}}, false, false, "inspect inspect open"},
		{"closed", fake{ready: []bool{false, true}}, false, false, "inspect connect inspect open"},
		{"cancel", fake{ready: []bool{false}, cancelled: true}, false, true, "inspect connect"},
		{"unknown", fake{unavailableAt: 1}, false, true, "inspect"},
		{"swapped", fake{ready: []bool{true}, unavailableAt: 2}, false, true, "inspect inspect"},
		{"still-locked", fake{ready: []bool{false, false}}, false, true, "inspect connect inspect"},
		{"gui-error", fake{ready: []bool{true, true}, failGUI: true}, false, true, "inspect inspect open"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			msg, err := run(&tc.p, tc.statusOnly)
			if (err != nil) != tc.fail || tc.statusOnly && msg != "STATUS" || strings.Join(tc.p.steps, " ") != tc.sequence {
				t.Fatal(tc.p.steps, msg, err)
			}
		})
	}
}

func TestVerifyNeverAttaches(t *testing.T) {
	f := &fake{ready: []bool{false}}
	if !errors.Is(ensure(f, false), closed) || len(f.steps) != 1 {
		t.Fatal(f.steps)
	}
}
func TestLocations(t *testing.T) {
	dir := t.TempDir()
	root := filepath.Join(dir, "Vault")
	other := filepath.Join(dir, "Vault-extra")
	for _, d := range []string{root, other} {
		if e := os.Mkdir(d, 0700); e != nil {
			t.Fatal(e)
		}
	}
	if location(root, root) != "внутри папки" || location(root, other) != "вне папки" {
		t.Fatal("path prefix")
	}
	if location(root, filepath.Join(root, "absent")) != "путь не найден" {
		t.Fatal("missing")
	}
	if location(root, "relative") != "неизвестно" {
		t.Fatal("relative")
	}
	t.Setenv("CLAUDE_CONFIG_DIR", root)
	t.Setenv("CODEX_HOME", other)
	for _, p := range []string{filepath.Join(root, "history.jsonl"), filepath.Join(other, "history.jsonl")} {
		if e := os.WriteFile(p, []byte("do-not-display"), 0600); e != nil {
			t.Fatal(e)
		}
	}
	text, e := auditText(root)
	if e != nil || strings.Contains(text, "do-not-display") || strings.Contains(text, dir) || !strings.Contains(text, "внутри папки") || !strings.Contains(text, "вне папки") {
		t.Fatal(e, text)
	}
}
