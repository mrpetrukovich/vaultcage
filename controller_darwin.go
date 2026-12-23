package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

func displayError(string) {} // the menu presents stderr
func start(args []string) error {
	m := mac{}
	if home, e := os.UserHomeDir(); e == nil && filepath.IsAbs(home) {
		if len(args) == 1 {
			if image, ok := strings.CutPrefix(args[0], "--choose-vault="); ok {
				return chooseVault(home, image)
			}
			if text, ok := strings.CutPrefix(args[0], "--say="); ok {
				fmt.Println(tr(text))
				return nil
			}
			if name, ok := strings.CutPrefix(args[0], "--create-vault="); ok {
				return createVault(home, name, os.Stdin)
			}
			if mode, ok := strings.CutPrefix(args[0], "--tunnel="); ok {
				return serveTunnel(home, mode)
			}
			if owner, ok := strings.CutPrefix(args[0], "--route="); ok {
				return serveRoute(home, owner)
			}
			switch args[0] {
			case "--servers":
				list, err := loadServers(home)
				if len(list) > 0 {
					fmt.Println(strings.Join(list, "\n"))
				}
				return err
			case "--save-servers":
				return saveServers(home, os.Stdin)
			case "--check-servers":
				return checkServers(home)
			}
		}
		m, _ = loadVault(home)
	}
	err := startMac(args)
	var deferred *deferredLock
	if errors.As(err, &deferred) {
		deferred.Reason = m.named(deferred.Reason)
		// Only the native menu consumes this typed temporary-failure response.
		if json.NewEncoder(os.Stdout).Encode(deferred) == nil {
			os.Exit(75)
		}
	}
	if err != nil {
		return errors.New(m.named(err.Error()))
	}
	return nil
}
func startMac(args []string) error {
	if len(args) != 1 {
		return message("An action is required.")
	}
	p, err := newPlatform(true)
	if err != nil {
		return err
	}
	m := p.(mac)
	switch args[0] {
	case "--vault":
		st, err := os.Lstat(m.image)
		return json.NewEncoder(os.Stdout).Encode(map[string]any{"name": filepath.Base(m.root), "root": m.root, "image": m.image, "exists": err == nil && st.IsDir()})
	case "--root":
		fmt.Println(m.root)
		return nil
	case "--status":
		msg, e := run(p, true)
		if e == nil {
			fmt.Println(m.named(msg))
		}
		return e
	case "--state":
		s, e := p.inspect()
		if e != nil {
			return e
		}
		return json.NewEncoder(os.Stdout).Encode(map[string]bool{"ready": s.ready, "external": m.external(), "pendingMount": s.detail == waitingDetail})
	case "--verify":
		return ensure(p, false)
	case "--prepare":
		return ensure(p, true)
	case "--open":
		_, e := run(p, false)
		return e
	case "--history":
		if err = ensure(p, false); err != nil {
			return err
		}
		msg, e := auditText(m.root)
		if e == nil {
			fmt.Println(m.named(msg))
		}
		return e
	case "--usage":
		if err := ensure(m, false); err != nil {
			return err
		}
		report, err := volumeUsage(m.root)
		if err != nil {
			return err
		}
		if err := ensure(m, false); err != nil {
			return err
		}
		fmt.Println(m.named(report.summary()))
		return nil
	case "--holders":
		if err := ensure(m, false); err != nil {
			return err
		}
		report, err := volumeUsage(m.root)
		if err != nil {
			return err
		}
		return json.NewEncoder(os.Stdout).Encode(append([]holder{}, report.holders...))
	case "--close-force":
		return m.forceClose(true)
	case "--close":
		return m.closeVolume(0, "")
	case "--lid-close":
		return m.lidClose()
	case "--event-close":
		// Never attach a closed image in response to a sleep or lock notification.
		plan, err := m.inspect()
		if err != nil {
			return err
		}
		if !plan.ready {
			if plan.detail == waitingDetail {
				return message("The image is still attached without a folder. Check Disk Utility.")
			}
			return nil
		}
		return m.closeVolume(0, "")
	}
	if token, ok := strings.CutPrefix(args[0], "--retry-close="); ok && token != "" {
		return m.closeVolume(0, token)
	}
	if threshold := idleThreshold(args[0]); threshold > 0 {
		return m.closeVolume(threshold, "")
	}
	return message("Unknown action.")
}

func (m mac) external() bool {
	exe, e := os.Executable()
	if e != nil {
		return false
	}
	path, e := filepath.EvalSymlinks(exe)
	if e != nil {
		return false
	}
	rel, e := filepath.Rel(m.root, path)
	if e != nil || filepath.IsLocal(rel) {
		return false
	}
	// A different spelling of the same volume must not allow self-ejection.
	return differentDisk(path, m.root)
}

var hidPattern = regexp.MustCompile(`"HIDIdleTime"\s*=\s*([0-9]+)`)

func idleThreshold(action string) time.Duration {
	switch action {
	case "--idle-5":
		return 5 * time.Minute
	case "--idle-15":
		return 15 * time.Minute
	case "--idle-30":
		return 30 * time.Minute
	case "--idle-60":
		return time.Hour
	}
	return 0
}

func idleEnough(data []byte, threshold time.Duration) bool {
	if threshold <= 0 {
		return false
	}
	matches := hidPattern.FindAllSubmatch(data, -1)
	if len(matches) == 0 {
		return false
	}
	for _, match := range matches {
		n, e := strconv.ParseUint(string(match[1]), 10, 64)
		if e != nil || n < uint64(threshold) {
			return false
		}
	}
	return true
}
func idleCheck(threshold time.Duration) error {
	b, e := exec.Command("/usr/sbin/ioreg", "-c", "IOHIDSystem", "-r", "-d", "1").Output()
	if e != nil || !hidPattern.Match(b) {
		return message("Mac idle time is unavailable. Check the vault “{v}”.")
	}
	if !idleEnough(b, threshold) {
		return cancelled
	}
	return nil
}

type holder struct {
	PID  int    `json:"pid"`
	Name string `json:"name"`
}

type volumeUsers struct {
	count         int
	claude, codex bool
	holders       []holder
}

func (u volumeUsers) summary() string {
	if u.count == 0 {
		return tr("No open files or working folders in the vault “{v}”.")
	}
	message := fmt.Sprintf(tr("The vault “{v}” is in use. Programs with open files or working folders in it: %d."), u.count)
	if u.claude {
		message += " " + tr("Claude is among them.")
	}
	if u.codex {
		message += " " + tr("Codex is among them.")
	}
	return message
}

// Claude Code runs from a file named after its version, such as 2.1.354.
var claudeVersion = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`)

func holderName(command string) string {
	if claudeVersion.MatchString(command) {
		return "claude"
	}
	return command
}

var usageUnknown = message("Could not check whether the vault “{v}” is in use. Locking cancelled.")

// Only request process IDs and command labels, never file paths or command lines.
// The helper keeps a directory descriptor open during the scan. Seeing it is a
// positive control against treating an empty or restricted scan as a free disk.
func volumeUsage(root string) (volumeUsers, error) {
	guard, err := os.Open(root)
	if err != nil {
		return volumeUsers{}, usageUnknown
	}
	defer guard.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/sbin/lsof", "-nP", "-Fpc", "+f", "--", root)
	cmd.Dir = "/"
	var warnings bytes.Buffer
	cmd.Stderr = &warnings
	data, err := cmd.Output()
	if err != nil || warnings.Len() != 0 {
		return volumeUsers{}, usageUnknown
	}
	users, err := parseUsage(data, os.Getpid())
	if err != nil {
		return volumeUsers{}, err
	}
	// That scan does not list UNIX sockets, but macOS refuses to eject a disk with an open one.
	real, err := filepath.EvalSymlinks(root)
	if err != nil {
		return volumeUsers{}, usageUnknown
	}
	cmd = exec.CommandContext(ctx, "/usr/sbin/lsof", "-nPw", "-U", "-Fpcn")
	cmd.Dir = "/"
	if data, err = cmd.Output(); err != nil && len(data) == 0 {
		return volumeUsers{}, usageUnknown
	}
	return addSockets(users, data, root, real), nil
}

// addSockets reads socket paths only to compare them with the volume; they are never shown.
func addSockets(users volumeUsers, data []byte, roots ...string) volumeUsers {
	pid, name := 0, ""
	for _, line := range strings.Split(string(data), "\n") {
		if line == "" {
			continue
		}
		switch line[0] {
		case 'p':
			pid, _ = strconv.Atoi(line[1:])
			name = ""
		case 'c':
			name = holderName(line[1:])
		case 'n':
			known := pid == 0 || slices.ContainsFunc(users.holders, func(h holder) bool { return h.PID == pid })
			if !known && slices.ContainsFunc(roots, func(root string) bool { return strings.HasPrefix(line[1:], root+"/") }) {
				users.count++
				users.holders = append(users.holders, holder{pid, name})
			}
		}
	}
	return users
}

func parseUsage(data []byte, self int) (volumeUsers, error) {
	seen := make(map[int]bool)
	var users volumeUsers
	pid := 0
	for _, line := range strings.Split(string(data), "\n") {
		if line == "" {
			continue
		}
		switch line[0] {
		case 'p':
			n, err := strconv.Atoi(line[1:])
			if err != nil || n < 0 {
				return volumeUsers{}, usageUnknown
			}
			pid = n
			if !seen[pid] && pid != self {
				users.count++
			}
			seen[pid] = true
		case 'c', 'f':
			if !seen[pid] {
				return volumeUsers{}, usageUnknown
			}
			if line[0] == 'c' && pid != self {
				name := holderName(line[1:])
				users.holders = append(users.holders, holder{pid, name})
				switch strings.ToLower(name) {
				case "claude", "claude-code":
					users.claude = true
				case "codex", "codex-cli":
					users.codex = true
				}
			}
		default:
			return volumeUsers{}, usageUnknown
		}
	}
	if !seen[self] {
		return volumeUsers{}, usageUnknown
	}
	return users, nil
}

type deferredLock struct {
	Session string `json:"session"`
	Reason  string `json:"reason"`
}

func (d *deferredLock) Error() string { return d.Reason }

// Device numbers may be reused after a new attachment. A delayed request
// belongs only to the same image process and device, never to a later mount.
func (m mac) attachment(s snapshot, device string) string {
	for _, im := range s.Images {
		if im.Path == m.image && im.AttachmentPID > 0 && diskName.MatchString(device) {
			return strconv.Itoa(im.AttachmentPID) + "-" + strings.TrimPrefix(device, "/dev/")
		}
	}
	return ""
}

func permitClose(session, expected string) error {
	if expected != "" && session != expected {
		return message("The vault “{v}” was reconnected. The delayed lock is cancelled.")
	}
	return nil
}

func blockedClose(reason, session string, idle bool) error {
	if session == "" || idle {
		return errors.New(reason)
	}
	return &deferredLock{Session: session, Reason: reason}
}

var diskName = regexp.MustCompile(`^/dev/disk[0-9]+(s[0-9]+)*$`)

type ejectPlan struct{ volume, disk string }

var wholeDisk = regexp.MustCompile(`^/dev/disk[0-9]+$`)

// The mounted APFS volume belongs to a synthesized disk. The image's
// partition map identifies its backing device. Never derive it by number.
func imageEjectPlan(img image, root string) (ejectPlan, error) {
	var plan ejectPlan
	invalid := message("Could not identify the disk of the vault “{v}”. Locking cancelled.")
	if !img.Encrypted {
		return ejectPlan{}, invalid
	}
	for _, v := range img.Entities {
		if v.Mount != "" {
			if v.Mount != root || plan.volume != "" || !diskName.MatchString(v.Device) {
				return ejectPlan{}, invalid
			}
			plan.volume = v.Device
		}
		switch v.Hint {
		case "GUID_partition_scheme", "Apple_partition_scheme", "FDisk_partition_scheme":
			if plan.disk != "" || !wholeDisk.MatchString(v.Device) {
				return ejectPlan{}, invalid
			}
			plan.disk = v.Device
		}
	}
	if plan.volume == "" {
		return ejectPlan{}, invalid
	}
	if plan.disk == "" {
		// Images without a partition table may expose just one mounted node.
		if len(img.Entities) != 1 {
			return ejectPlan{}, invalid
		}
		plan.disk = plan.volume
	}
	return plan, nil
}

func (m mac) ejectPlan(s snapshot) (ejectPlan, error) {
	st, err := m.validate(s)
	if err != nil {
		return ejectPlan{}, err
	}
	if !st.ready {
		return ejectPlan{}, closed
	}
	for _, img := range s.Images {
		if img.Path == m.image {
			return imageEjectPlan(img, m.root)
		}
	}
	return ejectPlan{}, closed
}

var ejectCode = regexp.MustCompile(`(?:^|[^0-9])(-[0-9]{4,8})\b`)

func ejectFailure(output []byte, exit int, session string, idle bool) error {
	// Do not display diskutil output. It can contain private paths and process names.
	text := strings.ToLower(string(output))
	code := fmt.Sprintf(tr("diskutil exit code: %d."), exit)
	if match := ejectCode.FindStringSubmatch(text); match != nil {
		code = fmt.Sprintf(tr("macOS code: %s."), match[1])
	}
	switch {
	case strings.Contains(text, "diskmanagement framework"), strings.Contains(text, "diskarbitration framework"):
		return errors.New(tr("The macOS disk service is unavailable.") + " " + code)
	case strings.Contains(text, "not permitted"), strings.Contains(text, "permission denied"), strings.Contains(text, "not authorized"), strings.Contains(text, "недостаточно прав"):
		return errors.New(tr("macOS refused to lock the vault “{v}”. Check the app permissions.") + " " + code)
	case strings.Contains(text, "resource busy"), strings.Contains(text, "is busy"), strings.Contains(text, "in use"), strings.Contains(text, "dissented by pid"), strings.Contains(text, "занят"), strings.Contains(text, "0xf8da0002"):
		return blockedClose(tr("macOS reports that the vault “{v}” is in use.")+" "+code, session, idle)
	case strings.Contains(text, "could not find disk"), strings.Contains(text, "no such device"), strings.Contains(text, "not found"):
		return errors.New(tr("The disk of the vault “{v}” was not found. Refresh the status.") + " " + code)
	}
	return errors.New(tr("macOS did not confirm that the vault “{v}” is locked. Refresh the status.") + " " + code)
}

func ejectCommand(device string) *exec.Cmd {
	cmd := exec.Command("/usr/sbin/diskutil", "eject", device)
	cmd.Dir = "/"
	cmd.Env = append(os.Environ(), "LC_ALL=C")
	return cmd
}

func (m mac) verifyDetached(after snapshot) error {
	for _, img := range after.Images {
		if img.Path == m.image {
			return message("The image is still attached.")
		}
		for _, v := range img.Entities {
			if v.Mount == m.root {
				return message("The folder is used by another volume.")
			}
		}
	}
	return nil
}

// forceClose serves the confirmed menu command (kill) and the lid (no kill).
// Timers and screen lock use closeVolume and never force.
func (m mac) forceClose(kill bool) error {
	if !m.external() {
		return message("Run the app from another disk, outside the vault “{v}”.")
	}
	s, err := readImages()
	if err != nil {
		return err
	}
	plan, err := m.ejectPlan(s)
	if err != nil {
		return err
	}
	// Killing comes first so that programs do not keep running with Vault data in
	// memory. A failed scan must not stop an emergency close.
	users, scanErr := volumeUsage(m.root)
	for _, h := range users.holders {
		if kill && h.PID > 1 && h.PID != os.Getppid() && h.Name != "Finder" {
			_ = syscall.Kill(h.PID, syscall.SIGKILL)
		}
	}
	next, err := readImages()
	if err != nil {
		return err
	}
	if again, e := m.ejectPlan(next); e != nil || again != plan || m.attachment(next, again.volume) != m.attachment(s, plan.volume) {
		return message("The disk of the vault “{v}” has changed. Locking cancelled.")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/hdiutil", "detach", plan.disk, "-force")
	cmd.Dir = "/"
	detachErr := cmd.Run()
	for n := 0; ; n++ {
		after, e := readImages()
		if e == nil {
			e = m.verifyDetached(after)
		}
		if e == nil {
			break
		}
		if n == 12 {
			if detachErr != nil {
				return message("macOS could not disconnect the vault “{v}” even by force. It is still open.")
			}
			return fmt.Errorf("%w %w", message("Locking is not confirmed."), e)
		}
		time.Sleep(250 * time.Millisecond)
	}
	if scanErr != nil {
		fmt.Println(m.named(tr("The vault “{v}” is locked. The list of programs was unavailable, so some of them may still be running.")))
	}
	return nil
}

// lidClose always disconnects, busy or not. Programs are not killed: their
// documents can still be saved elsewhere. Another sleep hook may disconnect
// the image at the same moment, so a failed look or attempt is repeated.
func (m mac) lidClose() error {
	var err error
	for n := 0; n < 8; n++ {
		if n > 0 {
			time.Sleep(500 * time.Millisecond)
		}
		var plan state
		if plan, err = m.inspect(); err != nil {
			continue
		}
		if !plan.ready && plan.detail != waitingDetail {
			return nil
		}
		if !plan.ready {
			err = message("The image is still attached without a folder. Check Disk Utility.")
			continue
		}
		if err = m.forceClose(false); err == nil {
			return nil
		}
	}
	return err
}

func (m mac) closeVolume(threshold time.Duration, expected string) error {
	auto := threshold > 0
	check := func() error { return idleCheck(threshold) }
	if auto {
		if e := check(); e != nil {
			return e
		}
	}
	if !m.external() {
		return message("Run the app from another disk, outside the vault “{v}”.")
	}
	s, e := readImages()
	if e != nil {
		return e
	}
	plan, e := m.ejectPlan(s)
	if e != nil {
		return e
	}
	session := m.attachment(s, plan.volume)
	if err := permitClose(session, expected); err != nil {
		return err
	}
	free := func() error {
		users, err := volumeUsage(m.root)
		if err != nil {
			return err
		}
		if users.count != 0 {
			return blockedClose(users.summary(), session, auto)
		}
		return nil
	}
	return detachChecked(plan.disk, auto, free, check, func() (string, error) {
		next, e := readImages()
		if e != nil {
			return "", e
		}
		actual, err := m.ejectPlan(next)
		if err != nil {
			return "", err
		}
		if actual != plan {
			return "", message("The disk of the vault “{v}” has changed. Locking cancelled.")
		}
		if err := permitClose(m.attachment(next, actual.volume), session); err != nil {
			return "", err
		}
		return actual.disk, nil
	}, func(id string) error {
		output, err := ejectCommand(id).CombinedOutput()
		if err == nil {
			return nil
		}
		var exit *exec.ExitError
		if !errors.As(err, &exit) {
			return message("Could not start diskutil. Check the vault “{v}”.")
		}
		after, readErr := readImages()
		if readErr != nil {
			return readErr
		}
		if m.verifyDetached(after) == nil {
			return nil
		}
		still, planErr := m.ejectPlan(after)
		if planErr != nil || still != plan || m.attachment(after, still.volume) != session {
			return message("The vault “{v}” changed while it was being locked. Refresh the status.")
		}
		return ejectFailure(output, exit.ExitCode(), session, auto)
	}, func() error {
		after, e := readImages()
		if e != nil {
			return e
		}
		// Disk Arbitration and the image registry can update at different times.
		for n := 0; n < 6 && m.verifyDetached(after) != nil; n++ {
			time.Sleep(250 * time.Millisecond)
			after, e = readImages()
			if e != nil {
				return e
			}
		}
		return m.verifyDetached(after)
	})
}

func detachChecked(id string, auto bool, free, idle func() error, current func() (string, error), detach func(string) error, verify func() error) error {
	if e := free(); e != nil {
		return e
	}
	actual, e := current()
	if e != nil {
		return e
	}
	if actual != id || !diskName.MatchString(id) {
		return message("The disk identifier has changed.")
	}
	if auto {
		if e = idle(); e != nil {
			return e
		}
	}
	if e = detach(id); e != nil {
		return e
	}
	if e = verify(); e != nil {
		return fmt.Errorf("%w %w", message("Locking is not confirmed."), e)
	}
	return nil
}
