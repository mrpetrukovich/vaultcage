package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"regexp"
	"syscall"
	"time"
)

type mac struct{ root, image string }

func newPlatform(_ bool) (platform, error) {
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		return nil, errors.New("Не удалось определить домашнюю папку.")
	}
	return loadVault(home)
}

type entity struct {
	Hint   string `json:"content-hint"`
	Device string `json:"dev-entry"`
	Mount  string `json:"mount-point"`
}
type image struct {
	AttachmentPID int      `json:"hdid-pid"`
	Path          string   `json:"image-path"`
	Encrypted     bool     `json:"image-encrypted"`
	Entities      []entity `json:"system-entities"`
}
type snapshot struct {
	Images []image `json:"images"`
}

func (m mac) inspect() (state, error) {
	snap, err := readImages()
	if err != nil {
		return state{}, err
	}
	return m.validate(snap)
}

// readImages waits for two equal answers in a row. While any other image is
// being attached, macOS may briefly omit the mount point of ours.
func readImages() (snapshot, error) {
	last, err := readImagesOnce()
	for n := 0; n < 10; n++ {
		time.Sleep(60 * time.Millisecond)
		next, e := readImagesOnce()
		if err == nil && e == nil && reflect.DeepEqual(last, next) {
			return next, nil
		}
		last, err = next, e
	}
	return last, err
}
func readImagesOnce() (snapshot, error) {
	data, err := exec.Command("/usr/bin/hdiutil", "info", "-plist").Output()
	if err != nil {
		return snapshot{}, errors.New("macOS не вернула список образов.")
	}
	convert := exec.Command("/usr/bin/plutil", "-convert", "json", "-o", "-", "--", "-")
	convert.Stdin = bytes.NewReader(data)
	data, err = convert.Output()
	var snap snapshot
	if err != nil || json.Unmarshal(data, &snap) != nil || snap.Images == nil {
		return snapshot{}, errors.New("Не удалось прочитать список образов.")
	}
	return snap, nil
}

const apfsVolume = "41504653-0000-11AA-AA11-00306543ECAC"
const waitingDetail = "ATTACHED • образ подключён, том ожидает подключения в ~/Vault"

var volumeName = regexp.MustCompile(`^/dev/disk[0-9]+s[0-9]+$`)

type macPlan struct {
	state
	device string // only for a single unmounted APFS volume in the expected image
}

func (m mac) validate(s snapshot) (state, error) {
	plan, err := m.plan(s)
	return plan.state, err
}

func (m mac) plan(s snapshot) (macPlan, error) {
	bad := func(reason string) (macPlan, error) { return macPlan{}, errors.New(reason) }
	info, err := os.Lstat(m.image)
	if err != nil || !info.IsDir() {
		return bad("Не найден ~/Vault.sparsebundle или путь является ссылкой.")
	}
	var attached, ready bool
	var device string
	for _, img := range s.Images {
		if img.Path == "" {
			return bad("Путь к одному из образов неизвестен.")
		}
		if img.Path != m.image {
			for _, e := range img.Entities {
				if e.Mount == m.root {
					return bad("Папка занята другим образом.")
				}
			}
			continue
		}
		if attached {
			return bad("Найдено несколько подключений Vault. Проверьте Дисковую утилиту.")
		}
		attached = true
		if !img.Encrypted {
			return bad("Шифрование образа не подтверждено.")
		}
		for _, e := range img.Entities {
			if e.Mount != "" {
				if e.Mount != m.root {
					return bad("Vault открыт в другой папке. Сохраните работу, извлеките Vault в Finder и откройте через замок. Повторно вводить пароль сейчас не нужно.")
				}
				if ready {
					return bad("Несколько томов указывают на ~/Vault.")
				}
				ready = true
			}
			if e.Hint == apfsVolume {
				if device != "" || !volumeName.MatchString(e.Device) {
					return bad("Не удалось однозначно определить том APFS. Проверьте Дисковую утилиту.")
				}
				device = e.Device
			}
		}
		if !ready && device == "" {
			return bad("Образ уже подключён. Не удалось определить том Vault. Проверьте Дисковую утилиту.")
		}
	}
	target, err := os.Lstat(m.root)
	if err == nil {
		if !target.IsDir() {
			return bad("Вместо папки Vault найден файл или ссылка.")
		}
		parent, e := os.Stat(filepath.Dir(m.root))
		if e != nil {
			return bad("Не удалось проверить родительскую папку.")
		}
		mounted := target.Sys().(*syscall.Stat_t).Dev != parent.Sys().(*syscall.Stat_t).Dev
		if ready && mounted {
			return macPlan{state: state{true, "OPEN • encrypted • ~/Vault"}}, nil
		}
		if mounted || ready {
			return bad("Проверка точки подключения не пройдена.")
		}
		entries, e := os.ReadDir(m.root)
		if e != nil || len(entries) != 0 {
			return bad("Папка недоступна или содержит файлы вне образа. Ничего не изменено.")
		}
	} else if !os.IsNotExist(err) || ready {
		return bad("Папка Vault недоступна.")
	}
	if attached {
		return macPlan{state{false, waitingDetail}, device}, nil
	}
	return macPlan{state: state{false, "CLOSED • ~/Vault"}}, nil
}
func (m mac) connect() error {
	// Serialize local launches without writing a lock file into the mount point.
	dir, e := os.Open(m.image)
	if e != nil {
		return e
	}
	defer dir.Close()
	if e = syscall.Flock(int(dir.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); e != nil {
		return errors.New("Не удалось получить блокировку. Проверьте другой запуск.")
	}
	return m.connectChecked(readImages, func(name string, args ...string) error {
		return exec.Command(name, args...).Run()
	})
}

// Recheck the image, device and empty directory under the same lock.
// A failed mount must never fall back to attaching the image a second time.
func (m mac) connectChecked(read func() (snapshot, error), run func(string, ...string) error) error {
	current := func() (macPlan, error) {
		snap, err := read()
		if err != nil {
			return macPlan{}, err
		}
		return m.plan(snap)
	}
	before, err := current()
	if err != nil || before.ready {
		return err
	}
	if before.device != "" {
		if err := os.Mkdir(m.root, 0700); err != nil && !os.IsExist(err) {
			return errors.New("Не удалось подготовить папку ~/Vault.")
		}
	}
	next, err := current()
	if err != nil || next.ready {
		return err
	}
	if next.device != before.device {
		return errors.New("Подключение Vault изменилось. Обновите статус.")
	}
	if next.device != "" {
		if run("/usr/sbin/diskutil", "mount", "nobrowse", "-mountPoint", m.root, next.device) != nil {
			return errors.New("Том уже подключён к системе. Не удалось открыть его в ~/Vault. Проверьте Дисковую утилиту.")
		}
		return nil
	}
	// Without a terminal hdiutil shows the macOS password dialog. Do not add
	// -agentpass: macOS 27 then fails at once and never asks.
	if run("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", m.root, m.image) != nil {
		return errors.New("Подключение отменено или не удалось.")
	}
	return nil
}
func (m mac) reveal() error {
	cmd := exec.Command("/usr/bin/open", ".")
	cmd.Dir = m.root
	if cmd.Run() != nil {
		return errors.New("Vault подключён. Finder не открыл окно. Нажмите ⌘⇧G в Finder и введите ~/Vault.")
	}
	return nil
}
func differentDisk(a, b string) bool {
	left, e := os.Stat(a)
	if e != nil {
		return false
	}
	right, e := os.Stat(b)
	if e != nil {
		return false
	}
	return left.Sys().(*syscall.Stat_t).Dev != right.Sys().(*syscall.Stat_t).Dev
}
