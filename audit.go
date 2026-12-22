package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

type auditEntry struct {
	Agent  string
	Name   string
	Status string
}

type auditResult struct {
	Inside  int
	Outside int
	Missing int
	Unknown int
	Entries []auditEntry
}

func (a *auditResult) add(agent, label, status string) {
	a.Entries = append(a.Entries, auditEntry{agent, label, status})
	switch status {
	case "внутри папки":
		a.Inside++
	case "вне папки":
		a.Outside++
	case "путь не найден":
		a.Missing++
	default:
		a.Unknown++
	}
}

// Enumerate basenames only for versioned SQLite files. Never read or return filenames from the user.
var dbPattern = regexp.MustCompile(`^([[:alnum:]_-]+)\.sqlite(-wal|-shm|-journal)?$`)

func sqliteCategory(name string) string {
	parts := dbPattern.FindStringSubmatch(strings.ToLower(name))
	if len(parts) == 0 {
		return ""
	}
	raw := strings.TrimRight(parts[1], "0123456789")
	raw = strings.TrimSuffix(raw, "_")
	switch raw {
	case "thread_history", "state", "logs", "memories", "turn_metadata", "goals", "queue":
		return raw
	default:
		return "другие"
	}
}

func (a *auditResult) addDatabases(root, dir, group string) {
	if !filepath.IsAbs(dir) {
		a.add(group, "SQLite", "неизвестно")
		return
	}
	entries, e := os.ReadDir(dir)
	if e != nil {
		status := "нет доступа"
		if os.IsNotExist(e) {
			status = "путь не найден"
		}
		a.add(group, "SQLite", status)
		return
	}
	seen := map[string]bool{}
	for _, d := range entries {
		category := sqliteCategory(d.Name())
		if category == "" {
			continue
		}
		status := location(root, filepath.Join(dir, d.Name()))
		k := category + ":" + status
		if !seen[k] {
			a.add(group, "SQLite "+category, status)
			seen[k] = true
		}
	}
	if len(seen) == 0 {
		a.add(group, "SQLite", "путь не найден")
	}
}

func audit(root string) (auditResult, error) {
	a := auditResult{}
	home, e := os.UserHomeDir()
	if e != nil {
		return a, e
	}
	for _, spec := range []struct {
		id, label, folder, variable string
		paths                       []string
	}{
		{"claude", "Claude Code", ".claude", "CLAUDE_CONFIG_DIR", []string{"projects", "history.jsonl", "file-history", "sessions", "session-env", "backups", "memory-store", "memory.db", "memory.db-wal", "memory.db-shm", "paste-cache", "plans", "debug", "todos"}},
		{"codex", "Codex", ".codex", "CODEX_HOME", []string{"sessions", "archived_sessions", "history.jsonl", "session_index.jsonl", "shell_snapshots", "memories", "log"}},
	} {
		dir := os.Getenv(spec.variable)
		if dir == "" {
			dir = filepath.Join(home, spec.folder)
		}
		for _, p := range spec.paths {
			a.add(spec.label, p, location(root, filepath.Join(dir, p)))
		}
		if spec.id == "codex" {
			a.addDatabases(root, dir, spec.label)
		}
	}
	return a, nil
}

func (a auditResult) text() string {
	var out strings.Builder
	fmt.Fprintf(&out, "Внутри папки — %d   ·   Снаружи — %d\nНе найдены — %d   ·   Не определены — %d\n", a.Inside, a.Outside, a.Missing, a.Unknown)
	for _, agent := range []string{"Claude Code", "Codex"} {
		fmt.Fprintf(&out, "\n%s\n", agent)
		for _, s := range []string{"вне папки", "внутри папки", "нет доступа", "неизвестно"} {
			var names []string
			for _, v := range a.Entries {
				if v.Agent == agent && v.Status == s {
					names = append(names, v.Name)
				}
			}
			if len(names) > 0 {
				fmt.Fprintf(&out, "%s — %s\n", s, strings.Join(names, ", "))
			}
		}
		if !hasKnown(a, agent) {
			out.WriteString("Данные по проверенным путям не найдены.\n")
		}
	}
	if a.Outside > 0 {
		out.WriteString("\nПри запуске в клетке новые данные Claude остаются в хранилище. Прежние останутся на месте.\n")
	}
	out.WriteString("\nУчитываются категории путей, а не число переписок. Проверено расположение, права агентов и шифрование файлов не оценивались. Настройки терминала могут отличаться.")
	return out.String()
}
func hasKnown(a auditResult, agent string) bool {
	for _, v := range a.Entries {
		if v.Agent == agent && v.Status != "путь не найден" {
			return true
		}
	}
	return false
}
func auditText(root string) (string, error) {
	a, e := audit(root)
	if e != nil {
		return "", e
	}
	return a.text(), nil
}
