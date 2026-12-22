package main

import (
	"bytes"
	"errors"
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
		return "", errors.New("Имя хранилища не подходит. Нужны обычные буквы и цифры, без точки в начале, кавычек и двоеточий.")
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
		return mac{}, errors.New("Настройка хранилища повреждена. Выберите хранилище заново.")
	}
	return mac{filepath.Join(home, name), image}, nil
}

// freeFolder accepts a missing or empty folder that can become the mount point.
func freeFolder(root string) error {
	st, err := os.Lstat(root)
	if os.IsNotExist(err) {
		return nil
	}
	if err == nil && st.IsDir() {
		if entries, e := os.ReadDir(root); e == nil && len(entries) == 0 {
			return nil
		}
	}
	return errors.New("Папка с таким именем уже есть в домашней папке и не пуста. Возьмите другое имя.")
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
				return errors.New("Сначала заблокируйте текущее хранилище.")
			}
		}
	}
	name, err := vaultName(image)
	if err != nil {
		return err
	}
	st, err := os.Lstat(image)
	if err != nil || !st.IsDir() {
		return errors.New("Выберите зашифрованный образ с окончанием .sparsebundle.")
	}
	// hdiutil reports resolved paths, so compare against the same spelling later.
	if image, err = filepath.EvalSymlinks(image); err != nil || !filepath.IsAbs(image) {
		return errors.New("Путь к образу недоступен.")
	}
	out, err := exec.Command("/usr/bin/hdiutil", "isencrypted", image).Output()
	if err != nil || !bytes.Contains(out, []byte("encrypted: YES")) {
		return errors.New("Этот образ не зашифрован. VaultCage работает только с зашифрованными.")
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
		return errors.New("Не удалось сохранить настройку хранилища.")
	}
	return nil
}

// createVault makes a new encrypted image in the home folder. The password
// comes from standard input and is passed on the same way, never in arguments.
func createVault(home, name string, input io.Reader) error {
	image := filepath.Join(home, name+vaultExt)
	if clean, err := vaultName(image); err != nil || clean != name {
		return errors.New("Имя хранилища не подходит. Нужны обычные буквы и цифры, без точки в начале, кавычек и двоеточий.")
	}
	if _, err := os.Lstat(image); !os.IsNotExist(err) {
		return errors.New("Хранилище с таким именем уже есть. Выберите его или возьмите другое имя.")
	}
	if err := freeFolder(filepath.Join(home, name)); err != nil {
		return err
	}
	password, err := io.ReadAll(io.LimitReader(input, 1025))
	if err != nil || len(password) < 8 || len(password) > 1024 || bytes.ContainsAny(password, "\x00\n\r") {
		return errors.New("Нужен пароль не короче 8 символов.")
	}
	cmd := exec.Command("/usr/bin/hdiutil", "create", "-quiet", "-size", vaultSize, "-fs", "APFS", "-volname", name,
		"-type", "SPARSEBUNDLE", "-encryption", "AES-256", "-stdinpass", image)
	cmd.Stdin = bytes.NewReader(password)
	if cmd.Run() != nil {
		return errors.New("macOS не создала хранилище. Проверьте свободное место.")
	}
	return chooseVault(home, image)
}

// named puts the storage name into messages written for the default one.
func (m mac) named(text string) string {
	name := filepath.Base(m.root)
	if name == "Vault" || name == "." {
		return text
	}
	if rest, ok := strings.CutPrefix(text, "Vault"); ok {
		text = ". Vault" + rest
	}
	disk := "«" + name + "»"
	text = strings.NewReplacer("VaultCage", "VaultCage", "~/Vault"+vaultExt, m.image, "~/Vault", "~/"+name, ". Vault", ". Диск "+disk, "на Vault", "на диске "+disk, "Vault", "диск "+disk).Replace(text)
	return strings.TrimPrefix(text, ". ")
}
