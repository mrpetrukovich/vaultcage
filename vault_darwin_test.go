package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestVaultSetting(t *testing.T) {
	home := t.TempDir()
	m, err := loadVault(home)
	if err != nil || m.root != filepath.Join(home, "Vault") || m.image != filepath.Join(home, "Vault.sparsebundle") {
		t.Fatal(m, err)
	}
	if m.named("Vault ~/Vault") != "Vault ~/Vault" {
		t.Fatal("default name changed")
	}
	if err := os.MkdirAll(filepath.Dir(vaultFile(home)), 0700); err != nil {
		t.Fatal(err)
	}
	for text, ok := range map[string]bool{
		"/Volumes/Disk/Моя работа.sparsebundle": true,
		"":                       false,
		"relative.sparsebundle":  false,
		"/a/../b.sparsebundle":   false,
		"/a/.ssh.sparsebundle":   false,
		"/a/b.dmg":               false,
		"/a/x$(id).sparsebundle": false,
		"/a/b.sparsebundle\n":    false,
		"/a/.sparsebundle":       false,
		"/a/" + strings.Repeat("x", 65) + vaultExt: false,
	} {
		if err := os.WriteFile(vaultFile(home), []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
		m, err := loadVault(home)
		if ok != (err == nil) {
			t.Fatal(text, err)
		}
		if ok && (m.root != filepath.Join(home, "Моя работа") || m.named("Vault занят. Папка ~/Vault") != "Диск «Моя работа» занят. Папка ~/Моя работа") {
			t.Fatal(m, m.named("Vault"))
		}
	}
}

func TestVaultRejected(t *testing.T) {
	home := t.TempDir()
	plain := filepath.Join(home, "plain.sparsebundle")
	if err := os.Mkdir(plain, 0700); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(home, "link.sparsebundle")
	if err := os.Symlink(plain, link); err != nil {
		t.Fatal(err)
	}
	for _, image := range []string{plain, link, filepath.Join(home, "missing.sparsebundle")} {
		if chooseVault(home, image) == nil {
			t.Fatal("accepted", image)
		}
	}
	if err := os.MkdirAll(filepath.Join(home, "busy", "file"), 0700); err != nil {
		t.Fatal(err)
	}
	for name, password := range map[string]string{"plain": "long enough", "busy": "long enough", "../up": "long enough", "short": "1234567", "lines": "long\nenough"} {
		if createVault(home, name, strings.NewReader(password)) == nil {
			t.Fatal("created", name)
		}
	}
	if _, err := os.Stat(vaultFile(home)); !os.IsNotExist(err) {
		t.Fatal("setting written after a refusal")
	}
}
