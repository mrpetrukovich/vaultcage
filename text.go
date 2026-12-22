package main

import (
	_ "embed"
	"encoding/json"
	"os"
	"os/exec"
	"regexp"
	"sync"
)

// strings.json holds every text the user sees. The English text is the key.
// The menu reads the same file, and cage.command asks the helper (--say).
//
//go:embed strings.json
var stringsFile []byte

var translations = func() map[string]map[string]string {
	var table map[string]map[string]string
	if err := json.Unmarshal(stringsFile, &table); err != nil {
		panic(err)
	}
	return table
}()

// The menu passes its language on. Scripts in Terminal ask the same settings:
// the language chosen for the app, then the language of the Mac.
var language = sync.OnceValue(func() string {
	if set := os.Getenv("VAULTCAGE_LANG"); set != "" {
		return set
	}
	for _, domain := range []string{"local.vaultcage", "-g"} {
		if out, err := exec.Command("/usr/bin/defaults", "read", domain, "AppleLanguages").Output(); err == nil {
			return pickLanguage(string(out))
		}
	}
	return "en"
})

var languageCode = regexp.MustCompile(`(?m)^[\s("]*(en|ru|zh)\b`)

func pickLanguage(list string) string {
	if match := languageCode.FindStringSubmatch(list); match != nil {
		return match[1]
	}
	return "en"
}

func tr(text string) string {
	if translated := translations[text][language()]; translated != "" {
		return translated
	}
	return text
}

// message is an error written in English and translated when it is shown.
type message string

func (m message) Error() string { return tr(string(m)) }
