package main

import (
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
)

func TestMain(m *testing.M) {
	language = func() string { return "en" }
	os.Exit(m.Run())
}

// Every text shown to the user is in strings.json, in all languages, and nothing else is.
func TestTranslations(t *testing.T) {
	goText := regexp.MustCompile(`\b(?:message|tr|bad|T)\(("(?:[^"\\]|\\.)*")`)
	shellText := regexp.MustCompile(`\b(?:say|fail) '([^']*)'`)
	used := map[string]bool{inside: true, outside: true, missing: true, noAccess: true, unknown: true, "other": true}
	for _, pattern := range []string{"*.go", "mac/*.swift", "mac/*.command"} {
		files, _ := filepath.Glob(pattern)
		for _, file := range files {
			if strings.HasSuffix(file, "_test.go") {
				continue
			}
			data, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			for _, line := range strings.Split(string(data), "\n") {
				// diskutil may answer in the language of the Mac.
				if regexp.MustCompile(`\p{Cyrillic}|\p{Han}`).MatchString(line) && !strings.Contains(line, "strings.Contains(text,") {
					t.Error(file, "text outside strings.json:", line)
				}
			}
			for _, match := range goText.FindAllStringSubmatch(string(data), -1) {
				text, err := strconv.Unquote(match[1])
				if err != nil {
					t.Fatal(file, match[1], err)
				}
				used[text] = true
			}
			if strings.HasSuffix(file, ".command") {
				for _, match := range shellText.FindAllStringSubmatch(string(data), -1) {
					used[match[1]] = true
				}
			}
		}
	}
	for text := range used {
		if translations[text] == nil {
			t.Error("not in strings.json:", text)
		}
	}
	places := regexp.MustCompile(`\{[a-z]+\}|%[a-z]`)
	sorted := func(s string) []string {
		list := places.FindAllString(s, -1)
		slices.Sort(list)
		return slices.Compact(list)
	}
	for text, all := range translations {
		if !used[text] {
			t.Error("unused:", text)
		}
		for _, lang := range []string{"ru", "zh"} {
			if all[lang] == "" || !slices.Equal(sorted(text), sorted(all[lang])) {
				t.Error(lang, "missing or different placeholders:", text)
			}
		}
	}
}

func TestLanguage(t *testing.T) {
	for list, want := range map[string]string{
		"(\n    \"ru-RU\",\n    \"en-US\"\n)\n":             "ru",
		"(\n    \"de-DE\",\n    \"zh-Hans-CN\",\n    en\n)": "zh",
		"(\n    en\n)\n":      "en",
		"(\n    \"fr-FR\"\n)": "en",
		"":                    "en",
	} {
		if got := pickLanguage(list); got != want {
			t.Errorf("%q: %s", list, got)
		}
	}
}
