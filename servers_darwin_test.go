package main

import (
	"bufio"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"testing"
)

func TestServerList(t *testing.T) {
	home := t.TempDir()
	if list, err := loadServers(home); err != nil || list != nil {
		t.Fatal(list, err)
	}
	if err := saveServers(home, strings.NewReader(" me@203.0.113.5:2222 \n\nbackup.example\n")); err != nil {
		t.Fatal(err)
	}
	if list, err := loadServers(home); err != nil || strings.Join(list, " ") != "me@203.0.113.5:2222 backup.example" {
		t.Fatal(list, err)
	}
	for _, bad := range []string{"-oProxyCommand=x", "a b", "me@", "host:0", "host:70000", "me@-x", "host;ls"} {
		if saveServers(home, strings.NewReader(bad)) == nil {
			t.Error("accepted", bad)
		}
	}
	// A damaged list must not look like an empty one: that would open the direct route.
	os.WriteFile(serversFile(home), []byte("???"), 0o600)
	if _, err := loadServers(home); err == nil {
		t.Error("damaged list accepted")
	}
}

func TestTunnelSites(t *testing.T) {
	for address, want := range map[string][2]bool{ // only Claude, all sites
		"api.anthropic.com:443": {true, true}, "claude.ai:443": {true, true}, "API.Claude.com.:443": {true, true},
		"evilclaude.ai:443": {false, true}, "claude.ai.evil.com:443": {false, true}, "claude.ai:22": {false, true},
		"github.com:22": {false, true}, "localhost:80": {}, "x.localhost:80": {}, "127.0.0.1:80": {}, "10.0.0.1:22": {},
		"169.254.169.254:80": {}, "[::1]:80": {}, "[::ffff:127.0.0.1]:80": {}, "": {},
	} {
		if got := [2]bool{(&tunnel{}).allowed(address), (&tunnel{all: true}).allowed(address)}; got != want {
			t.Errorf("%q: %v", address, got)
		}
	}
}

// fakeServer is the SOCKS side of an SSH tunnel. It answers every connection with its name.
func fakeServer(t *testing.T, name string) *link {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				head := make([]byte, 8)
				if _, err := io.ReadFull(conn, head); err != nil {
					return
				}
				io.CopyN(io.Discard, conn, int64(head[7])+2)
				conn.Write([]byte{5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
				if line, err := bufio.NewReader(conn).ReadString('\n'); err == nil {
					io.WriteString(conn, name+" "+line)
				}
			}()
		}
	}()
	done := make(chan struct{})
	return &link{server: name, port: listener.Addr().(*net.TCPAddr).Port, done: done,
		stop: func() { listener.Close(); close(done) }}
}

func TestTunnelReserve(t *testing.T) {
	real := dialServer
	defer func() { dialServer = real }()
	up := map[string]*link{"main": fakeServer(t, "main"), "reserve": fakeServer(t, "reserve")}
	dialServer = func(server, _ string) (*link, error) {
		if up[server] == nil {
			return nil, message("no answer")
		}
		return up[server], nil
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go http.Serve(listener, &tunnel{servers: []string{"main", "reserve"}})
	ask := func(address string) string {
		conn, err := net.Dial("tcp4", listener.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		io.WriteString(conn, "CONNECT "+address+" HTTP/1.1\r\nHost: "+address+"\r\n\r\n")
		reader := bufio.NewReader(conn)
		response, err := http.ReadResponse(reader, &http.Request{Method: "CONNECT"})
		if err != nil {
			t.Fatal(err)
		}
		if response.StatusCode != 200 {
			return response.Status[:3]
		}
		if response.Proto != "HTTP/1.0" {
			t.Fatal("nc of macOS refuses", response.Proto)
		}
		io.WriteString(conn, "hi\n")
		line, _ := reader.ReadString('\n')
		return strings.TrimSpace(line)
	}
	step := func(address, want string) {
		t.Helper()
		if got := ask(address); got != want {
			t.Fatalf("%s: got %q, want %q", address, got, want)
		}
	}
	step("api.anthropic.com:443", "main hi")
	step("example.com:443", "403")
	up["main"].stop()
	up["main"] = nil
	step("api.anthropic.com:443", "reserve hi")
	up["reserve"].stop()
	up["reserve"] = nil
	step("api.anthropic.com:443", "502") // no server: no network, never a direct connection
}
