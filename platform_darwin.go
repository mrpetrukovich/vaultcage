package main

import (
	"bytes"
	"encoding/json"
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
		return nil, message("Could not find the home folder.")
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
		return snapshot{}, message("macOS did not return the list of disk images.")
	}
	convert := exec.Command("/usr/bin/plutil", "-convert", "json", "-o", "-", "--", "-")
	convert.Stdin = bytes.NewReader(data)
	data, err = convert.Output()
	var snap snapshot
	if err != nil || json.Unmarshal(data, &snap) != nil || snap.Images == nil {
		return snapshot{}, message("Could not read the list of disk images.")
	}
	return snap, nil
}

const apfsVolume = "41504653-0000-11AA-AA11-00306543ECAC"
const waitingDetail = "ATTACHED • waiting to be mounted at {path}"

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
	bad := func(reason message) (macPlan, error) { return macPlan{}, reason }
	info, err := os.Lstat(m.image)
	if err != nil || !info.IsDir() {
		return bad("{image} was not found or is a link.")
	}
	var attached, ready bool
	var device string
	for _, img := range s.Images {
		if img.Path == "" {
			return bad("The path of one of the images is unknown.")
		}
		if img.Path != m.image {
			for _, e := range img.Entities {
				if e.Mount == m.root {
					return bad("The folder is used by another image.")
				}
			}
			continue
		}
		if attached {
			return bad("The vault “{v}” is attached more than once. Check Disk Utility.")
		}
		attached = true
		if !img.Encrypted {
			return bad("Encryption of the image is not confirmed.")
		}
		for _, e := range img.Entities {
			if e.Mount != "" {
				if e.Mount != m.root {
					return bad("The vault “{v}” is open in another folder. Save your work, eject it in Finder and open it from the lock menu. Do not enter the password again now.")
				}
				if ready {
					return bad("Several volumes point to {path}.")
				}
				ready = true
			}
			if e.Hint == apfsVolume {
				if device != "" || !volumeName.MatchString(e.Device) {
					return bad("Could not identify the APFS volume. Check Disk Utility.")
				}
				device = e.Device
			}
		}
		if !ready && device == "" {
			return bad("The image is attached, but the volume of the vault “{v}” was not found. Check Disk Utility.")
		}
	}
	target, err := os.Lstat(m.root)
	if err == nil {
		if !target.IsDir() {
			return bad("A file or link was found instead of the folder {path}.")
		}
		parent, e := os.Stat(filepath.Dir(m.root))
		if e != nil {
			return bad("Could not check the parent folder.")
		}
		mounted := target.Sys().(*syscall.Stat_t).Dev != parent.Sys().(*syscall.Stat_t).Dev
		if ready && mounted {
			return macPlan{state: state{true, "OPEN • encrypted • {path}"}}, nil
		}
		if mounted || ready {
			return bad("The mount point check failed.")
		}
		entries, e := os.ReadDir(m.root)
		if e != nil || len(entries) != 0 {
			return bad("The folder {path} is unavailable or contains files outside the image. Nothing was changed.")
		}
	} else if !os.IsNotExist(err) || ready {
		return bad("The folder {path} is unavailable.")
	}
	if attached {
		return macPlan{state{false, waitingDetail}, device}, nil
	}
	return macPlan{state: state{false, "CLOSED • {path}"}}, nil
}
func (m mac) connect() error {
	// Serialize local launches without writing a lock file into the mount point.
	dir, e := os.Open(m.image)
	if e != nil {
		return e
	}
	defer dir.Close()
	if e = syscall.Flock(int(dir.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); e != nil {
		return message("Another launch is in progress. Try again.")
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
			return message("Could not prepare the folder {path}.")
		}
	}
	next, err := current()
	if err != nil || next.ready {
		return err
	}
	if next.device != before.device {
		return message("The connection of the vault “{v}” has changed. Refresh the status.")
	}
	if next.device != "" {
		if run("/usr/sbin/diskutil", "mount", "nobrowse", "-mountPoint", m.root, next.device) != nil {
			return message("The volume is attached, but it could not be opened in {path}. Check Disk Utility.")
		}
		return nil
	}
	// Without a terminal hdiutil shows the macOS password dialog. Do not add
	// -agentpass: macOS 27 then fails at once and never asks.
	if run("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", m.root, m.image) != nil {
		return message("The vault was not opened: cancelled or failed.")
	}
	return nil
}
func (m mac) reveal() error {
	cmd := exec.Command("/usr/bin/open", ".")
	cmd.Dir = m.root
	if cmd.Run() != nil {
		return message("The vault “{v}” is open, but Finder did not show it. Press ⌘⇧G in Finder and enter {path}.")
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
