package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// While the list of servers is not empty, the user settings of Claude Code name our local port
// as the only proxy. Every claude on this Mac reads them, wherever it is started. Claude does not
// fall back to a direct connection: when the app or the servers are off, it has no network.

const routePort = 18960

func routeValues() map[string]string {
	url, none := fmt.Sprintf("http://127.0.0.1:%d", routePort), "localhost,127.0.0.1,::1"
	return map[string]string{"HTTP_PROXY": url, "HTTPS_PROXY": url, "http_proxy": url, "https_proxy": url,
		"NO_PROXY": none, "no_proxy": none}
}

func readObject(file string) (map[string]any, error) {
	data, err := os.ReadFile(file)
	if os.IsNotExist(err) {
		return map[string]any{}, nil
	}
	if err != nil {
		return nil, err
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	var object map[string]any
	if err = decoder.Decode(&object); err != nil || object == nil {
		return nil, fmt.Errorf("%s %s", tr("This file is damaged and was not changed:"), file)
	}
	return object, nil
}

func writeObject(file string, object map[string]any) error {
	var data bytes.Buffer
	encoder := json.NewEncoder(&data)
	encoder.SetEscapeHTML(false)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(object); err != nil {
		return err
	}
	mode := os.FileMode(0o600)
	if st, err := os.Stat(file); err == nil {
		mode = st.Mode().Perm()
	}
	if err := os.MkdirAll(filepath.Dir(file), 0o700); err != nil {
		return err
	}
	if err := os.WriteFile(file+".vaultcage", data.Bytes(), mode); err != nil {
		return err
	}
	return os.Rename(file+".vaultcage", file)
}

const shellStart, shellEnd = "# BEGIN VaultCage servers", "# END VaultCage servers"

// setShell makes "claude" in Terminal start under the sandbox that closes the network
// for every program Claude runs. Only our marked block in ~/.zshrc is ever changed.
func setShell(home, launcher string, on bool) error {
	file := filepath.Join(home, ".zshrc")
	if real, err := filepath.EvalSymlinks(file); err == nil {
		file = real
	}
	data, err := os.ReadFile(file)
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	text := string(data)
	if start := strings.Index(text, shellStart); start >= 0 {
		end := strings.Index(text[start:], shellEnd)
		if end < 0 {
			return fmt.Errorf("%s %s", tr("This file is damaged and was not changed:"), file)
		}
		text = text[:start] + strings.TrimPrefix(text[start+end+len(shellEnd):], "\n")
	}
	if on {
		if text != "" && !strings.HasSuffix(text, "\n") {
			text += "\n"
		}
		quoted := "'" + strings.ReplaceAll(launcher, "'", `'\''`) + "'"
		text += shellStart + "\nunalias claude 2>/dev/null\nfunction claude { " + quoted + " \"$@\"; }\n" + shellEnd + "\n"
	}
	if text == string(data) {
		return nil
	}
	mode := os.FileMode(0o644)
	if st, err := os.Stat(file); err == nil {
		mode = st.Mode().Perm()
	}
	if err = os.WriteFile(file+".vaultcage", []byte(text), mode); err != nil {
		return err
	}
	return os.Rename(file+".vaultcage", file)
}

func setRoute(home string, on bool) error {
	program, err := os.Executable()
	if err != nil {
		return err
	}
	launcher := filepath.Join(filepath.Dir(filepath.Dir(program)), "Resources/only-servers.command")
	return errors.Join(setSettings(home, on), setShell(home, launcher, on))
}

// setSettings closes the direct route of Claude, or gives back the settings found before that.
func setSettings(home string, on bool) error {
	file := filepath.Join(home, ".claude/settings.json")
	if real, err := filepath.EvalSymlinks(file); err == nil {
		file = real
	}
	before := filepath.Join(home, "Library/Application Support/VaultCage/route-before.json")
	settings, err := readObject(file)
	if err != nil {
		return err
	}
	env, ok := settings["env"].(map[string]any)
	if !ok {
		if settings["env"] != nil {
			return fmt.Errorf("%s %s", tr("This file is damaged and was not changed:"), file)
		}
		env = map[string]any{}
	}
	_, missing := os.Stat(before)
	if !on {
		if missing != nil {
			return nil // never turned on
		}
		old, err := readObject(before)
		if err != nil {
			return err
		}
		for name := range routeValues() {
			delete(env, name)
			if value, found := old[name]; found {
				env[name] = value
			}
		}
	} else {
		same, old := true, map[string]any{}
		for name, value := range routeValues() {
			if env[name] != value {
				same = false
			}
			if was, found := env[name]; found {
				old[name] = was
			}
		}
		if same && missing == nil {
			return nil
		}
		if missing != nil {
			if err := writeObject(before, old); err != nil {
				return err
			}
		}
		for name, value := range routeValues() {
			env[name] = value
		}
	}
	settings["env"] = env
	if len(env) == 0 {
		delete(settings, "env")
	}
	if err := writeObject(file, settings); err != nil {
		return err
	}
	if !on {
		return os.Remove(before)
	}
	return nil
}

// serveRoute is started by the menu and works until the menu app ends.
func serveRoute(home, owner string) error {
	pid, err := strconv.Atoi(owner)
	if err != nil || pid < 2 {
		return message("An action is required.")
	}
	servers, err := loadServers(home)
	if err != nil {
		return err
	}
	if len(servers) == 0 {
		return nil
	}
	if err = os.Chdir("/"); err != nil {
		return err
	}
	if err = setRoute(home, true); err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", routePort))
	if err != nil {
		return err
	}
	null, _ := os.OpenFile("/dev/null", os.O_WRONLY, 0)
	os.Stderr = null
	t := &tunnel{servers: servers, all: true}
	defer t.close()
	stop := make(chan os.Signal, 1)
	notifyStop(stop)
	go http.Serve(listener, t)
	for n := 1; syscall.Kill(pid, 0) == nil; n++ {
		select {
		case <-stop:
			return nil
		case <-time.After(time.Second):
		}
		// Another program may rewrite the settings and open the direct route again.
		if n%5 == 0 {
			if list, err := loadServers(home); err == nil && len(list) > 0 {
				setRoute(home, true)
			}
		}
	}
	return nil
}
