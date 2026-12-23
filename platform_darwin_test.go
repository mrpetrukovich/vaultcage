package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestMacPreflight(t *testing.T) {
	dir := t.TempDir()
	m := mac{filepath.Join(dir, "Vault"), filepath.Join(dir, "Vault.sparsebundle")}
	if err := os.Mkdir(m.image, 0700); err != nil {
		t.Fatal(err)
	}
	expect := func(s snapshot, ok bool) {
		t.Helper()
		st, e := m.validate(s)
		if (e == nil) != ok || st.ready {
			t.Fatal(st, e)
		}
	}
	expect(snapshot{}, true)
	if e := os.Mkdir(m.root, 0700); e != nil {
		t.Fatal(e)
	}
	expect(snapshot{}, true)
	for _, img := range []image{
		{Path: "other", Entities: []entity{{Mount: m.root}}},
		{Path: m.image, Encrypted: false, Entities: []entity{{Mount: m.root}}},
		{Path: m.image, Encrypted: true, Entities: []entity{{Mount: "elsewhere"}}},
		{Path: m.image, Encrypted: true, Entities: []entity{{Mount: m.root}}},
		{Path: ""},
	} {
		expect(snapshot{[]image{img}}, false)
	}
	marker := filepath.Join(m.root, ".autodiskmounted")
	for text, ok := range map[string]bool{"": true, "data": false} {
		if e := os.WriteFile(marker, []byte(text), 0600); e != nil {
			t.Fatal(e)
		}
		expect(snapshot{}, ok)
	}
	if e := os.Remove(marker); e != nil {
		t.Fatal(e)
	}
	if e := os.WriteFile(filepath.Join(m.root, ".hidden"), nil, 0600); e != nil {
		t.Fatal(e)
	}
	expect(snapshot{}, false)
	if e := os.Rename(m.root, m.root+"2"); e != nil {
		t.Fatal(e)
	}
	if e := os.Symlink(m.root+"2", m.root); e != nil {
		t.Fatal(e)
	}
	expect(snapshot{}, false)
}

func TestResolvedLinks(t *testing.T) {
	d := t.TempDir()
	root := filepath.Join(d, "Vault")
	if e := os.Mkdir(root, 0700); e != nil {
		t.Fatal(e)
	}
	link := filepath.Join(d, "sessions")
	if e := os.Symlink(root, link); e != nil {
		t.Fatal(e)
	}
	if location(root, link) != inside {
		t.Fatal("inbound link")
	}
	if e := os.Symlink(d, filepath.Join(root, "out")); e != nil {
		t.Fatal(e)
	}
	if location(root, filepath.Join(root, "out")) != outside {
		t.Fatal("outbound link")
	}
}
func TestIdleTime(t *testing.T) {
	for _, tc := range []struct {
		text string
		want bool
	}{
		{"", false}, {`"HIDIdleTime" = 7199999999999`, false}, {`"HIDIdleTime" = 7200000000000`, true}, {`"HIDIdleTime" = 8000000000000 "HIDIdleTime" = 17`, false},
	} {
		if idleEnough([]byte(tc.text), 2*time.Hour) != tc.want {
			t.Fatal(tc.text)
		}
	}
}
func TestEjectGuard(t *testing.T) {
	for _, tc := range []struct{ name, want string }{
		{"active", "A"}, {"changed", "AC"}, {"awake", "ACI"}, {"busy", "ACID"}, {"still-present", "ACIDV"}, {"ok", "ACIDV"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			seq := ""
			stage := func(step, fail string) error {
				seq += step
				if tc.name == fail {
					return closed
				}
				return nil
			}
			e := detachChecked("/dev/disk5s1", true, func() error { return stage("A", "active") }, func() error { return stage("I", "awake") }, func() (string, error) {
				seq += "C"
				if tc.name == "changed" {
					return "/dev/disk6s1", nil
				}
				return "/dev/disk5s1", nil
			}, func(id string) error {
				if id != "/dev/disk5s1" {
					t.Fatal(id)
				}
				return stage("D", "busy")
			}, func() error { return stage("V", "still-present") })
			if (e == nil) != (tc.name == "ok") || seq != tc.want {
				t.Fatal(seq, e)
			}
		})
	}
}

func TestMacReconnect(t *testing.T) {
	for _, name := range []string{"pending", "no-folder", "mount-failed", "elsewhere", "ambiguous", "missing-hint", "bad-device", "changed", "disappeared", "new-file", "not-encrypted", "duplicate", "other-image", "closed"} {
		t.Run(name, func(t *testing.T) {
			d := t.TempDir()
			m := mac{filepath.Join(d, "Vault"), filepath.Join(d, "Vault.sparsebundle")}
			if err := os.Mkdir(m.image, 0700); err != nil {
				t.Fatal(err)
			}
			if name != "no-folder" {
				if err := os.Mkdir(m.root, 0700); err != nil {
					t.Fatal(err)
				}
			}
			reads, calls := 0, 0
			read := func() (snapshot, error) {
				reads++
				vol := entity{Hint: apfsVolume, Device: "/dev/disk83s2"}
				img := image{Path: m.image, Encrypted: true, Entities: []entity{{Device: "/dev/disk83"}, vol}}
				switch name {
				case "closed":
					return snapshot{}, nil
				case "elsewhere":
					img.Entities[1].Mount = "/Volumes/Vault"
				case "ambiguous":
					img.Entities = append(img.Entities, entity{Hint: apfsVolume, Device: "/dev/disk83s3"})
				case "missing-hint":
					img.Entities[1].Hint = ""
				case "bad-device":
					img.Entities[1].Device = "/dev/disk83"
				case "changed":
					if reads > 1 {
						img.Entities[1].Device = "/dev/disk91s2"
					}
				case "disappeared":
					if reads > 1 {
						return snapshot{}, nil
					}
				case "new-file":
					if reads > 1 {
						if err := os.WriteFile(filepath.Join(m.root, ".hidden"), nil, 0600); err != nil {
							t.Fatal(err)
						}
					}
				case "not-encrypted":
					img.Encrypted = false
				case "duplicate":
					return snapshot{[]image{img, img}}, nil
				case "other-image":
					return snapshot{[]image{img, {Path: "other", Entities: []entity{{Mount: m.root}}}}}, nil
				}
				return snapshot{[]image{img}}, nil
			}
			err := m.connectChecked(read, func(cmd string, args ...string) error {
				calls++
				if name == "closed" {
					if cmd != "/usr/bin/hdiutil" || !reflect.DeepEqual(args, []string{"attach", "-nobrowse", "-mountpoint", m.root, m.image}) {
						t.Fatal(cmd, args)
					}
					return nil
				}
				if cmd != "/usr/sbin/diskutil" || len(args) != 5 || args[0] != "mount" || args[1] != "nobrowse" || args[2] != "-mountPoint" || args[3] != m.root || args[4] != "/dev/disk83s2" {
					t.Fatal(cmd, args)
				}
				if name == "mount-failed" {
					return closed
				}
				return nil
			})
			ok := name == "pending" || name == "no-folder" || name == "closed"
			want := 0
			if ok || name == "mount-failed" {
				want = 1
			}
			if ok != (err == nil) || calls != want {
				t.Fatal("calls", calls, "error", err)
			}
		})
	}
}

func TestAutoLockIntervals(t *testing.T) {
	for _, minutes := range []int{5, 15, 30, 60} {
		threshold := idleThreshold(fmt.Sprintf("--idle-%d", minutes))
		if threshold != time.Duration(minutes)*time.Minute {
			t.Fatal(minutes, threshold)
		}
		exact := []byte(fmt.Sprintf(`"HIDIdleTime" = %d`, threshold.Nanoseconds()))
		early := []byte(fmt.Sprintf(`"HIDIdleTime" = %d`, threshold.Nanoseconds()-1))
		if !idleEnough(exact, threshold) || idleEnough(early, threshold) || idleEnough(append(exact, early...), threshold) {
			t.Fatal("wrong threshold", minutes)
		}
	}
	for _, bad := range []string{"--idle", "--idle-0", "--idle-1", "--idle--5", "--idle-60x", "--idle-120", "--idle-05"} {
		if idleThreshold(bad) != 0 {
			t.Fatal(bad)
		}
	}
}

func TestVolumeUsers(t *testing.T) {
	for _, tc := range []struct {
		name, raw string
		unknown   bool
		want      volumeUsers
	}{
		{"free", "p13\ncavctl\nf3\n", false, volumeUsers{}},
		{"working-directory", "p13\ncavctl\nf3\np14\nczsh\nfcwd\n", false, volumeUsers{count: 1, holders: []holder{{14, "zsh"}}}},
		{"agents", "p17\ncClaude\nf8\nf9\np13\ncavctl\nf4\np10\nccodex-cli\nfcwd\n", false, volumeUsers{2, true, true, []holder{{17, "Claude"}, {10, "codex-cli"}}}},
		{"unrelated-visible-only-on-other-disks", "p13\n", false, volumeUsers{}},
		{"empty", "", true, volumeUsers{}},
		{"missing-control", "p15\nccodex\n", true, volumeUsers{}},
		{"invalid", "p13\npbad\n", true, volumeUsers{}},
		{"orphan", "fcwd\np13\n", true, volumeUsers{}},
		{"unexpected-path", "p13\nnsecret\n", true, volumeUsers{}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			actual, err := parseUsage([]byte(tc.raw), 13)
			if (err != nil) != tc.unknown || !reflect.DeepEqual(actual, tc.want) {
				t.Fatal(actual, err)
			}
		})
	}
}

func TestDeferredCloseBinding(t *testing.T) {
	m := mac{root: "/example/Vault", image: "/example/Vault.sparsebundle"}
	device := "/dev/disk5s1"
	token := func(pid int, device string) string {
		return m.attachment(snapshot{Images: []image{{Path: "other", AttachmentPID: 7}, {Path: m.image, AttachmentPID: pid}}}, device)
	}
	id := token(101, device)
	if id != "101-disk5s1" || permitClose(id, id) != nil {
		t.Fatal(id)
	}
	for _, next := range []string{token(102, device), token(101, "/dev/disk6s1"), token(0, device), token(101, "oops")} {
		if permitClose(next, id) == nil {
			t.Fatal("reused old request", next)
		}
	}
	for _, test := range []struct {
		session     string
		idle, retry bool
	}{
		{id, false, true}, {id, true, false}, {"", false, false},
	} {
		e := blockedClose("busy", test.session, test.idle)
		b, ok := e.(*deferredLock)
		if ok != test.retry || (ok && b.Session != id) {
			t.Fatal(e)
		}
	}
}

func TestReleaseAfterBusy(t *testing.T) {
	device := "/dev/disk5s1"
	busy := true
	calls := 0
	check := func() error {
		if busy {
			return blockedClose("busy", "101-disk5s1", false)
		}
		return nil
	}
	attempt := func() error {
		return detachChecked(device, false, check, nil, func() (string, error) { return device, nil }, func(actual string) error {
			if actual != device {
				t.Fatal(actual)
			}
			calls++
			return nil
		}, func() error { return nil })
	}
	if _, ok := attempt().(*deferredLock); !ok || calls != 0 {
		t.Fatal("detached while busy")
	}
	busy = false
	if err := attempt(); err != nil || calls != 1 {
		t.Fatal(err, calls)
	}
}

func TestImageEjectPlan(t *testing.T) {
	const root = "/mock/Vault"
	disk := entity{Hint: "GUID_partition_scheme", Device: "/dev/disk71"}
	volume := entity{Device: "/dev/disk93s1", Mount: root, Hint: apfsVolume}
	for _, test := range []struct {
		name    string
		entries []entity
		want    string
	}{
		{"apfs", []entity{disk, {Device: "/dev/disk71s2"}, {Device: "/dev/disk93"}, volume}, disk.Device},
		{"reordered", []entity{volume, disk}, disk.Device},
		{"single volume", []entity{volume}, volume.Device},
		{"no table", []entity{{Device: "/dev/disk93"}, volume}, ""},
		{"unknown", nil, ""},
		{"no mount", []entity{disk}, ""},
		{"two tables", []entity{disk, disk, volume}, ""},
		{"another mount", []entity{disk, volume, {Device: "/dev/disk93s2", Mount: "/elsewhere"}}, ""},
		{"malformed table", []entity{{Hint: disk.Hint, Device: "/dev/disk71s1"}, volume}, ""},
	} {
		t.Run(test.name, func(t *testing.T) {
			plan, err := imageEjectPlan(image{Encrypted: true, Entities: test.entries}, root)
			if (err == nil) != (test.want != "") || plan.disk != test.want {
				t.Fatal(plan, err)
			}
			if err == nil {
				cmd := ejectCommand(plan.disk)
				if plan.volume != volume.Device || cmd.Dir != "/" || strings.Join(cmd.Args, " ") != "/usr/sbin/diskutil eject "+test.want {
					t.Fatal(cmd.Args)
				}
			}
		})
	}
	if _, err := imageEjectPlan(image{Entities: []entity{disk, volume}}, root); err == nil {
		t.Fatal("unencrypted")
	}
}

func TestEjectDiagnosis(t *testing.T) {
	for _, test := range []struct {
		msg, contains string
		retry         bool
	}{
		{"Resource busy", "is in use", true},
		{"Volume was dissented by PID 34", "is in use", true},
		{"status 0xf8da0002", "is in use", true},
		{"operation not permitted", "refused", false},
		{"Unable to use the DiskManagement framework", "unavailable", false},
		{"could not find disk", "not found", false},
		{"error (-69888)", "-69888", false},
		{"unclassified", "code: 1", false},
	} {
		body := []byte(test.msg + " /Users/private/document.txt")
		e := ejectFailure(body, 1, "101-disk93s1", false)
		_, retry := e.(*deferredLock)
		if retry != test.retry || !strings.Contains(e.Error(), test.contains) || strings.Contains(e.Error(), "private") || strings.Contains(e.Error(), "PID 34") {
			t.Fatal(e)
		}
		if _, ok := ejectFailure(body, 1, "101-disk93s1", true).(*deferredLock); ok {
			t.Fatal("idle bypass")
		}
	}
}

func TestVerifyDetached(t *testing.T) {
	m := mac{root: "/mock/Vault", image: "/mock/Vault.sparsebundle"}
	if m.verifyDetached(snapshot{}) != nil {
		t.Fatal("closed")
	}
	for _, im := range []image{{Path: m.image}, {Path: "other", Entities: []entity{{Mount: m.root}}}} {
		if m.verifyDetached(snapshot{Images: []image{im}}) == nil {
			t.Fatal("still attached")
		}
	}
}

func TestHolders(t *testing.T) {
	users, err := parseUsage([]byte("p7\ncavctl\nf3\np20\nc2.1.354\nfcwd\np21\ncnode\nfcwd\n"), 7)
	if err != nil || users.count != 2 || !users.claude || len(users.holders) != 2 || users.holders[0] != (holder{20, "claude"}) || users.holders[1] != (holder{21, "node"}) {
		t.Fatal(users, err)
	}
}

func TestUsageSeesSockets(t *testing.T) {
	data := []byte("p7\ncssh\nf3\nn/v/a/x.sock\nf4\nn/v/b\np8\ncother\nn/vault2/x\nn->0x1\n")
	users := addSockets(volumeUsers{}, data, "/v")
	if users.count != 1 || len(users.holders) != 1 || users.holders[0] != (holder{7, "ssh"}) {
		t.Fatal(users)
	}
	// A real socket in a real folder.
	dir, err := os.MkdirTemp("/private/tmp", "vs")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socket := exec.Command("/usr/bin/nc", "-lU", dir+"/s")
	socket.Dir = "/"
	if err = socket.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { socket.Process.Kill(); socket.Wait() }()
	for range 50 {
		if _, err = os.Stat(dir + "/s"); err == nil {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	out, _ := exec.Command("/usr/sbin/lsof", "-nPw", "-U", "-Fpcn").Output()
	if users = addSockets(volumeUsers{}, out, dir); users.count != 1 || users.holders[0].Name != "nc" {
		t.Fatal(users)
	}
}
