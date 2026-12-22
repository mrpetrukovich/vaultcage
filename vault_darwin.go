package main

import (
	"bytes"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// The only setting is the image path. The volume opens in the home folder
// under the same name. Without a setting this is ~/Vault.
const vaultExt = ".sparsebundle"

// The image grows with its contents, so this is a ceiling, not used space.
const vaultSize = "200g"

func vaultFile(home string) string {
	return filepath.Join(home, "Library", "Application Support", "VaultCage", "vault")
}

func vaultName(image string) (string, error) {
	name, ok := strings.CutSuffix(filepath.Base(image), vaultExt)
	if !ok || name == "" || len(name) > 64 || name != strings.TrimSpace(name) || strings.HasPrefix(name, ".") || strings.ContainsAny(name, "/:\\\"'$`\x00\n\r") {
		return "", message("This name does not work. Use letters and digits, without a leading dot, quotes or colons.")
	}
	return name, nil
}

func loadVault(home string) (mac, error) {
	data, err := os.ReadFile(vaultFile(home))
	if os.IsNotExist(err) {
		return mac{filepath.Join(home, "Vault"), filepath.Join(home, "Vault"+vaultExt)}, nil
	}
	image := string(data)
	name, bad := vaultName(image)
	if err != nil || bad != nil || !filepath.IsAbs(image) || filepath.Clean(image) != image {
		// Never fall back to another image silently.
		return mac{}, message("The vault setting is damaged. Choose the vault again.")
	}
	return mac{filepath.Join(home, name), image}, nil
}

// emptyFolder ignores the empty marker that hdiutil leaves in the mount point
// when a vault is opened again before macOS has finished closing it.
func emptyFolder(root string) bool {
	entries, err := os.ReadDir(root)
	if err != nil {
		return false
	}
	for _, entry := range entries {
		info, err := entry.Info()
		if err != nil || entry.Name() != ".autodiskmounted" || !info.Mode().IsRegular() || info.Size() != 0 {
			return false
		}
	}
	return true
}

// freeFolder accepts a missing or empty folder that can become the mount point.
func freeFolder(root string) error {
	st, err := os.Lstat(root)
	if os.IsNotExist(err) {
		return nil
	}
	if err == nil && st.IsDir() && emptyFolder(root) {
		return nil
	}
	return message("A folder with this name already exists in your home folder and is not empty. Choose another name.")
}

// chooseVault remembers another image. The current one must be closed first,
// otherwise an open disk would be left without its lock.
func chooseVault(home, image string) error {
	if current, err := loadVault(home); err == nil {
		snap, err := readImages()
		if err != nil {
			return err
		}
		for _, img := range snap.Images {
			if img.Path == current.image {
				return message("Lock the current vault first.")
			}
		}
	}
	name, err := vaultName(image)
	if err != nil {
		return err
	}
	st, err := os.Lstat(image)
	if err != nil || !st.IsDir() {
		return message("Choose an encrypted image that ends with .sparsebundle.")
	}
	// hdiutil reports resolved paths, so compare against the same spelling later.
	if image, err = filepath.EvalSymlinks(image); err != nil || !filepath.IsAbs(image) {
		return message("The path to the image is unavailable.")
	}
	out, err := exec.Command("/usr/bin/hdiutil", "isencrypted", image).Output()
	if err != nil || !bytes.Contains(out, []byte("encrypted: YES")) {
		return message("This image is not encrypted. VaultCage works only with encrypted ones.")
	}
	if err = freeFolder(filepath.Join(home, name)); err != nil {
		return err
	}
	file := vaultFile(home)
	if err = os.MkdirAll(filepath.Dir(file), 0700); err == nil {
		if err = os.WriteFile(file+".new", []byte(image), 0600); err == nil {
			err = os.Rename(file+".new", file)
		}
	}
	if err != nil {
		return message("Could not save the vault setting.")
	}
	return nil
}

// createVault makes a new encrypted image in the home folder. The password
// comes from standard input and is passed on the same way, never in arguments.
func createVault(home, name string, input io.Reader) error {
	image := filepath.Join(home, name+vaultExt)
	if clean, err := vaultName(image); err != nil || clean != name {
		return message("This name does not work. Use letters and digits, without a leading dot, quotes or colons.")
	}
	if _, err := os.Lstat(image); !os.IsNotExist(err) {
		return message("A vault with this name already exists. Choose it or use another name.")
	}
	if err := freeFolder(filepath.Join(home, name)); err != nil {
		return err
	}
	password, err := io.ReadAll(io.LimitReader(input, 1025))
	if err != nil || len(password) < 8 || len(password) > 1024 || bytes.ContainsAny(password, "\x00\n\r") {
		return message("The password must be at least 8 characters long.")
	}
	cmd := exec.Command("/usr/bin/hdiutil", "create", "-quiet", "-size", vaultSize, "-fs", "APFS", "-volname", name,
		"-type", "SPARSEBUNDLE", "-encryption", "AES-256", "-stdinpass", image)
	cmd.Stdin = bytes.NewReader(password)
	if cmd.Run() != nil {
		return message("macOS did not create the vault. Check the free disk space.")
	}
	return chooseVault(home, image)
}

// named fills in the vault name and paths.
func (m mac) named(text string) string {
	name := filepath.Base(m.root)
	return strings.NewReplacer("{v}", name, "{path}", "~/"+name, "{image}", m.image).Replace(text)
}
