package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

// The user's own servers: one "user@host:port" per line, the main one first.
// With a list, agents reach the network only through these servers over SSH.
// The sandbox denies every other route, so a failed tunnel means no network.

var serverLine = regexp.MustCompile(`^(?:([A-Za-z_][A-Za-z0-9_.-]{0,31})@)?([A-Za-z0-9][A-Za-z0-9.-]{0,252})(?::([0-9]{1,5}))?$`)

func serversFile(home string) string {
	return filepath.Join(home, "Library/Application Support/VaultCage/servers")
}

func parseServers(text string) ([]string, error) {
	var list []string
	for _, line := range strings.Split(text, "\n") {
		if line = strings.TrimSpace(line); line == "" {
			continue
		}
		match := serverLine.FindStringSubmatch(line)
		if match == nil {
			return nil, fmt.Errorf("%s %s", tr("This is not a server address:"), line)
		}
		if port, _ := strconv.Atoi(match[3]); match[3] != "" && (port < 1 || port > 65535) {
			return nil, fmt.Errorf("%s %s", tr("This is not a server address:"), line)
		}
		list = append(list, line)
	}
	return list, nil
}

// A damaged or unreadable list is an error, never "no servers": that would open the direct route.
func loadServers(home string) ([]string, error) {
	data, err := os.ReadFile(serversFile(home))
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return parseServers(string(data))
}

func saveServers(home string, input io.Reader) error {
	data, err := io.ReadAll(io.LimitReader(input, 64<<10))
	if err != nil {
		return err
	}
	list, err := parseServers(string(data))
	if err != nil {
		return err
	}
	file := serversFile(home)
	if err = os.MkdirAll(filepath.Dir(file), 0o700); err != nil {
		return err
	}
	if err = os.WriteFile(file+".new", []byte(strings.Join(list, "\n")), 0o600); err != nil {
		return err
	}
	if err = os.Rename(file+".new", file); err != nil {
		return err
	}
	return setRoute(home, len(list) > 0)
}

func sshCommand(server string, socks int, hostKeys string) *exec.Cmd {
	match := serverLine.FindStringSubmatch(server)
	args := []string{"-N", "-T", "-D", fmt.Sprintf("127.0.0.1:%d", socks),
		"-oBatchMode=yes", "-oStrictHostKeyChecking=" + hostKeys, "-oExitOnForwardFailure=yes",
		"-oConnectTimeout=6", "-oServerAliveInterval=10", "-oServerAliveCountMax=2",
		"-oControlMaster=no", "-oControlPath=none", "-oForwardAgent=no", "-oPermitLocalCommand=no"}
	if match[1] != "" {
		args = append(args, "-l", match[1])
	}
	if match[3] != "" {
		args = append(args, "-p", match[3])
	}
	cmd := exec.Command("/usr/bin/ssh", append(args, "--", match[2])...)
	cmd.Dir = "/" // never keep the vault busy
	return cmd
}

type link struct {
	server string
	port   int
	stop   func()
	done   chan struct{}
}

// Replaced in tests.
var dialServer = func(server, hostKeys string) (*link, error) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close()
	cmd := sshCommand(server, port, hostKeys)
	var reason strings.Builder
	cmd.Stderr = &reason
	if err = cmd.Start(); err != nil {
		return nil, err
	}
	l := &link{server: server, port: port, stop: func() { cmd.Process.Kill() }, done: make(chan struct{})}
	go func() { cmd.Wait(); close(l.done) }()
	for limit := time.After(12 * time.Second); ; {
		select {
		case <-l.done:
			lines := strings.Split(strings.TrimSpace(reason.String()), "\n")
			return nil, fmt.Errorf("%s", strings.TrimSpace(lines[len(lines)-1]))
		case <-limit:
			l.stop()
			return nil, message("no answer")
		case <-time.After(50 * time.Millisecond):
			// ssh listens only after the login succeeded.
			if conn, e := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", port)); e == nil {
				conn.Close()
				return l, nil
			}
		}
	}
}

// socks asks the SSH tunnel for host:port. The name is resolved on the server.
func socks(ctx context.Context, proxy int, address string) (net.Conn, error) {
	host, service, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	port, err := strconv.ParseUint(service, 10, 16)
	if err != nil || len(host) == 0 || len(host) > 255 {
		return nil, message("invalid address")
	}
	conn, err := (&net.Dialer{}).DialContext(ctx, "tcp4", fmt.Sprintf("127.0.0.1:%d", proxy))
	if err != nil {
		return nil, err
	}
	conn.SetDeadline(time.Now().Add(20 * time.Second))
	request := append([]byte{5, 1, 0, 5, 1, 0, 3, byte(len(host))}, host...)
	request = binary.BigEndian.AppendUint16(request, uint16(port))
	reply := make([]byte, 6)
	if _, err = conn.Write(request); err == nil {
		_, err = io.ReadFull(conn, reply) // 5 0, then 5 status 0 type
	}
	if err == nil && (reply[1] != 0 || reply[3] != 0) {
		err = message("the server could not connect")
	}
	if err == nil {
		size := map[byte]int64{1: 4, 4: 16}[reply[5]]
		if reply[5] == 3 {
			length := make([]byte, 1)
			_, err = io.ReadFull(conn, length)
			size = int64(length[0])
		}
		if err == nil {
			_, err = io.CopyN(io.Discard, conn, size+2)
		}
	}
	if err != nil {
		conn.Close()
		return nil, err
	}
	conn.SetDeadline(time.Time{})
	return conn, nil
}

const probe = "api.anthropic.com:443"

type tunnel struct {
	servers []string
	all     bool // every site, not only the ones Claude itself needs
	mu      sync.Mutex
	current *link
}

// connect keeps the working server and moves to the next one in the list when it is gone.
func (t *tunnel) connect() (*link, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.current != nil {
		select {
		case <-t.current.done:
			t.current = nil
		default:
			return t.current, nil
		}
	}
	for _, server := range t.servers {
		l, err := dialServer(server, "yes")
		if err == nil {
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			var conn net.Conn
			conn, err = socks(ctx, l.port, probe)
			cancel()
			if err == nil {
				conn.Close()
				t.current = l
				return l, nil
			}
			l.stop()
		}
		fmt.Fprintf(os.Stderr, "%s: %v\n", server, err)
	}
	return nil, message("None of your servers answers. The direct route stays closed.")
}

func (t *tunnel) close() {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.current != nil {
		t.current.stop()
	}
}

func notifyStop(stop chan<- os.Signal) { signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT) }

func (t *tunnel) dial(ctx context.Context, _, address string) (net.Conn, error) {
	l, err := t.connect()
	if err != nil {
		return nil, err
	}
	return socks(ctx, l.port, address)
}

func (t *tunnel) allowed(address string) bool {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return false
	}
	host = strings.TrimSuffix(strings.ToLower(host), ".")
	if t.all {
		// The server's own services and private network are not websites.
		ip := net.ParseIP(host)
		return host != "" && host != "localhost" && !strings.HasSuffix(host, ".localhost") &&
			(ip == nil || ip.IsGlobalUnicast() && !ip.IsPrivate())
	}
	if port != "443" {
		return false
	}
	for _, domain := range []string{"anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com"} {
		if host == domain || strings.HasSuffix(host, "."+domain) {
			return true
		}
	}
	return false
}

// Apps and browsers ask here which way to take. Only Claude's own sites go through the servers.
const proxyScript = `function FindProxyForURL(url, host) {
  host = host.toLowerCase().replace(/\.$/, "");
  var sites = ["anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com", "claudemcpcontent.com",
    "http-intake.logs.us5.datadoghq.com", "browser-intake-us5-datadoghq.com", "o1158394.ingest.us.sentry.io"];
  for (var i = 0; i < sites.length; i++)
    if (host == sites[i] || dnsDomainIs(host, "." + sites[i])) return "PROXY 127.0.0.1:18960";
  return "DIRECT";
}
`

func (t *tunnel) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet && r.URL.Host == "" && r.URL.Path == "/proxy.pac" {
		w.Header().Set("Content-Type", "application/x-ns-proxy-autoconfig")
		io.WriteString(w, proxyScript)
		return
	}
	if r.Method != http.MethodConnect {
		address := r.URL.Host
		if r.URL.Port() == "" {
			address = net.JoinHostPort(r.URL.Hostname(), "80")
		}
		if r.URL.Scheme != "http" || !t.allowed(address) {
			http.Error(w, "VaultCage: closed", http.StatusForbidden)
			return
		}
		proxy := httputil.ReverseProxy{Rewrite: func(*httputil.ProxyRequest) {},
			Transport: &http.Transport{DialContext: t.dial, DisableKeepAlives: true}}
		proxy.ServeHTTP(w, r)
		return
	}
	if !t.allowed(r.Host) {
		http.Error(w, "VaultCage: closed", http.StatusForbidden)
		return
	}
	up, err := t.dial(r.Context(), "tcp", r.Host)
	if err != nil {
		http.Error(w, "VaultCage: "+err.Error(), http.StatusBadGateway)
		return
	}
	defer up.Close()
	down, buffer, err := http.NewResponseController(w).Hijack()
	if err != nil {
		return
	}
	defer down.Close()
	// The nc of macOS, used for SSH, accepts only version 1.0 here.
	if _, err = io.WriteString(down, "HTTP/1.0 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	go func() {
		io.Copy(up, buffer.Reader)
		// Half-close: the answer may still be on its way.
		if c, ok := up.(*net.TCPConn); ok {
			c.CloseWrite()
		}
	}()
	io.Copy(down, up)
}

// serveTunnel prints its port and works until the given process ends.
func serveTunnel(home, mode string) error {
	kind, owner, _ := strings.Cut(mode, ":")
	pid, err := strconv.Atoi(owner)
	if err != nil || pid < 2 || (kind != "claude" && kind != "all") {
		return message("An action is required.")
	}
	servers, err := loadServers(home)
	if err != nil {
		return err
	}
	// Outlive Ctrl-C in the Terminal window, and never keep the vault busy.
	syscall.Setsid()
	if err = os.Chdir("/"); err != nil {
		return err
	}
	t := &tunnel{servers: servers, all: kind == "all"}
	if _, err = t.connect(); err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	go http.Serve(listener, t)
	fmt.Println(listener.Addr().(*net.TCPAddr).Port, t.current.server)
	os.Stdout.Close()
	null, _ := os.OpenFile("/dev/null", os.O_WRONLY, 0)
	os.Stderr = null // Claude owns the screen now
	for syscall.Kill(pid, 0) == nil {
		time.Sleep(time.Second)
	}
	t.close()
	return nil
}

// checkServers logs in to every server and shows the address websites see.
// A new server's key is remembered here, by the user's own action, and required later.
func checkServers(home string) error {
	servers, err := loadServers(home)
	if err != nil {
		return err
	}
	results := make([]string, len(servers))
	var wait sync.WaitGroup
	for i, server := range servers {
		wait.Add(1)
		go func() {
			defer wait.Done()
			address, err := exitAddress(server)
			if err != nil {
				results[i] = fmt.Sprintf("✗ %s: %v", server, err)
			} else {
				results[i] = fmt.Sprintf("✓ %s → %s", server, address)
			}
		}()
	}
	wait.Wait()
	fmt.Println(strings.Join(results, "\n"))
	return nil
}

func exitAddress(server string) (string, error) {
	l, err := dialServer(server, "accept-new")
	if err != nil {
		return "", err
	}
	defer l.stop()
	client := http.Client{Timeout: 15 * time.Second, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, address string) (net.Conn, error) { return socks(ctx, l.port, address) }}}
	response, err := client.Get("https://api.anthropic.com/cdn-cgi/trace")
	if err != nil {
		return "", err
	}
	defer response.Body.Close()
	for lines := bufio.NewScanner(io.LimitReader(response.Body, 4096)); lines.Scan(); {
		if ip, ok := strings.CutPrefix(lines.Text(), "ip="); ok && net.ParseIP(ip) != nil {
			return ip, nil
		}
	}
	return "", message("the server could not connect")
}
