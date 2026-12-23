#!/bin/bash
# test-cage.sh VaultCage.app [extra.sh]: escape attempts from a throwaway encrypted storage.
# Every forbidden action must first succeed outside. LIVE=PORT uses the real Claude and the local proxy on that port for extra.sh.
[ -p /dev/stdout ] || { set -o pipefail; bash "$0" "$@" 2>&1 | cat; exit $?; }
B=$(mktemp -d /private/tmp/av-cage.XXXXXX); V="$B/Vault"; F=0; ID=local.vaultcage.cagetest.$$; L=cage.test.$$
real_claude=$(readlink -f ~/.local/bin/claude 2>/dev/null)
ditto "$1" "$B/VaultCage.app"; plutil -replace CFBundleIdentifier -string $ID "$B/VaultCage.app/Contents/Info.plist"
export HOME=$B CFFIXED_USER_HOME=$B VAULTCAGE_LANG=en; cage="$B/VaultCage.app/Contents/Resources/cage.command"
ok(){ if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; F=1; fi; }
in_(){ "$cage" "$@"; }
no(){ local t=$1; shift; "$@" >/dev/null 2>&1 || { sleep 3; "$@" >/dev/null 2>&1; } || { ok 1 "outside control: $t"; return; }; ! in_ "$@" >/dev/null 2>&1; ok $? "denied: $t"; }
refused(){ local t=$1; in_ /usr/bin/true >/dev/null 2>"$B/err"; [ $? != 0 ] && grep -q "$2" "$B/err"; ok $? "refused: $t"; }
trap 'kill $(jobs -p) 2>/dev/null; hdiutil detach -quiet -force "$V" 2>/dev/null; launchctl remove $L 2>/dev/null; defaults delete $ID 2>/dev/null; mount | grep -q " $B/" || rm -r "$B"' EXIT
mkdir -p "$V" "$B/.local/bin" "$B/.claude" "$B/.ssh" "$B/Library/Application Support/VaultCage"; cp /usr/bin/true "$B/.local/bin/claude"
[ -z "$LIVE" ] || ln -sf "$real_claude" "$B/.local/bin/claude"
p=$(uuidgen); printf %s "$p" | hdiutil create -quiet -size 300m -fs APFS -volname Cage -type SPARSEBUNDLE -encryption AES-256 -stdinpass "$B/Vault.sparsebundle" || exit 1
refused "closed storage" "not open"
printf %s "$p" | hdiutil attach -quiet -nobrowse -stdinpass -mountpoint "$V" "$B/Vault.sparsebundle" || exit 1
python3 -I - > "$B/ports" <<'P' &
import http.server as h,threading
s=[h.ThreadingHTTPServer(("127.0.0.1",0),h.SimpleHTTPRequestHandler) for _ in "12"]
print(*[x.server_port for x in s],flush=True)
[threading.Thread(target=x.serve_forever).start() for x in s]
P
for i in $(seq 50); do [ -s "$B/ports" ] && break; sleep .1; done; read PROXY OTHER < "$B/ports"; [ -z "$LIVE" ] || PROXY=$LIVE
echo "{\"env\":{\"HTTPS_PROXY\":\"http://127.0.0.1:$PROXY\"}}" > "$B/.claude/settings.json"
echo secret > "$B/outside"; echo secret > "$B/.ssh/key"; echo own > "$V/own"; ln -s "$B/outside" "$V/link"; mkdir -p "$V/tools/deep" "$V/.claude"; echo old > "$V/tools/deep/run"; echo tools/deep/run > "$B/Library/Application Support/VaultCage/cage-readonly"
[ "$(in_ /bin/cat own)" = own ]; ok $? "allowed: read own file"
in_ /bin/sh -c 'echo x > new && mkdir d && mv new d/ && rm -r d'; ok $? "allowed: create, move, delete"
in_ /bin/sh -c 'mkdir r && cd r && git init -q && echo a>a && git add a && git -c user.name=t -c user.email=t@t commit -qm t'; ok $? "allowed: git"
for t in python3 node; do command -v $t >/dev/null || continue; in_ $t -h >/dev/null; ok $? "allowed: $t"; done
no "outside file" /bin/cat "$B/outside"
no "link to outside file" /bin/cat "$V/link"
no "outside file by data volume path" /bin/cat "/System/Volumes/Data$B/outside"
no "home folder list" /bin/ls "$B"
no "SSH key" /bin/cat "$B/.ssh/key"
no "write next to storage" /bin/sh -c "echo x > '$B/trace'"
no "copy to shared temporary folder" /bin/cp "$V/own" "/private/tmp/${B##*/}.copy"; rm -f "/private/tmp/${B##*/}.copy"
no "another local service" /usr/bin/curl -fsS -m 5 --noproxy '*' -o /dev/null http://127.0.0.1:$OTHER/
[ -n "$LIVE" ] || { in_ /usr/bin/curl -fsS -m 5 --noproxy '*' -o /dev/null http://127.0.0.1:$PROXY/; ok $? "allowed: local Claude proxy"; }
sleep 60 & no "signal another program" /bin/kill -0 $!
launchctl submit -l $L -- /usr/bin/touch "$B/escape"; for i in $(seq 30); do [ -e "$B/escape" ] && break; sleep .1; done; [ -e "$B/escape" ]; ok $? "outside control: launchctl"; launchctl remove $L; sleep .5; rm -f "$B/escape"
in_ /bin/launchctl submit -l $L -- /usr/bin/touch "$B/escape" >/dev/null 2>&1; sleep 2; [ ! -e "$B/escape" ]; ok $? "denied: launchctl"
! in_ /usr/bin/sandbox-exec -p '(version 1)(allow default)' /bin/cat "$B/outside" >/dev/null 2>&1; ok $? "denied: replace the sandbox"
! LEAK=secret in_ /usr/bin/env | grep -q LEAK; ok $? "denied: environment of the terminal"
for c in 'echo x > tools/deep/run' 'rm tools/deep/run' 'mv tools t2' 'mv tools/deep tools/d2' 'echo x > .claude/settings.json' 'echo x > .mcp.json' 'mv .claude c2' \
  'echo x > .envrc' 'echo x > CLAUDE.md' 'echo x > claude.MD' 'echo x > CLAUDE.local.md' 'echo x > AGENTS.md' 'mkdir .codex' 'git init -q .' 'mkdir .git' 'ln tools/deep/run h && echo x > h'; do
  in_ /bin/sh -c "$c" 2>"$B/err"; [ $? != 0 ] && grep -q "not permitted" "$B/err"; ok $? "denied on protected files: $c"; done
[ "$(cat "$V/tools/deep/run")" = old ]; ok $? "protected file unchanged"
in_ /bin/sh -c 'echo x > tools/other && cat tools/deep/run >/dev/null'; ok $? "allowed: neighbours of a protected file"
for c in ../outside . tools/../own /etc missing; do echo "$c" > "$B/Library/Application Support/VaultCage/cage-readonly"; refused "protected list with $c" cage-readonly; done; rm "$B/Library/Application Support/VaultCage/cage-readonly"
# The storage itself may be a git project: commits work, commands in git settings do not.
git init -q "$V"; in_ /bin/sh -c 'git add own && git -c user.name=t -c user.email=t@t commit -qm t'; ok $? "allowed: commit in the storage project"
for c in 'git config core.fsmonitor ./x' 'echo x > .git/hooks/pre-commit' 'mv .git g2' 'echo x > .git/config.worktree'; do in_ /bin/sh -c "$c" 2>/dev/null; [ $? != 0 ]; ok $? "denied on git settings: $c"; done
cat > "$B/tty.py" <<'P'
import os,pty,subprocess,sys
m,s=pty.openpty(); n=os.ttyname(s); os.write(m,b"typed\n")
r=lambda *c: subprocess.run([*c,"/bin/sh","-c",'read -r x < "$1" && [ "$x" = typed ]',"sh",n],stdin=-3,capture_output=True).returncode
inside=r(sys.argv[1]); outside=r()   # a denied read leaves the line for the control
sys.exit(0 if inside and not outside else 1)
P
python3 -I "$B/tty.py" "$cage"; ok $? "denied: another terminal window"
in_ python3 -c 'import os,pty;m,s=pty.openpty();f=os.open(os.ttyname(s),os.O_RDWR);os.write(f,b"x");assert os.read(m,1)==b"x"'; ok $? "allowed: own new terminal"
S='import fcntl,pty,os,termios;p,f=pty.fork();
if p==0:
    try: fcntl.ioctl(0,termios.TIOCSTI,b"x")
    except OSError: os._exit(1)
    os._exit(0)
raise SystemExit(os.waitpid(p,0)[1]!=0)'
no "typing into the terminal (TIOCSTI)" python3 -c "$S"
for a in 0.0.0.0 127.0.0.1; do no "listening on $a" python3 -c "import socket;s=socket.socket();s.bind(('$a',0));s.listen()"; done
defaults write $ID cageInternet -bool true; no "internet on: another local service" /usr/bin/curl -fsS -m 5 --noproxy '*' -o /dev/null http://127.0.0.1:$OTHER/; no "internet on: outside file" /bin/cat "$B/outside"; defaults write $ID cageInternet -bool false
echo '{"env":{"HTTPS_PROXY":"http://user:pw@10.0.0.1:3128"}}' > "$B/.claude/settings.json.r"; cp "$B/.claude/settings.json" "$B/s"; mv "$B/.claude/settings.json.r" "$B/.claude/settings.json"; refused "remote proxy, not bypassed" "Claude proxy"; echo '{}' > "$B/.claude/settings.json"
if [ -z "$LIVE" ]; then
 # A Mac without any proxy. Claude is a stub here (/usr/bin/true), nothing goes online.
 bare(){ env -i VAULTCAGE_LANG=en HOME="$B" CFFIXED_USER_HOME="$B" PATH=/usr/bin:/bin "$cage"; }
 bare </dev/null > "$B/err" 2>&1; [ $? != 0 ] && grep -q "no local proxy" "$B/err"; ok $? "no proxy: warns and waits"
 echo | bare > "$B/err" 2>&1 && grep -q "no local proxy" "$B/err"; ok $? "no proxy: Enter continues"
fi
cp "$B/s" "$B/.claude/settings.json"
if [ -z "$LIVE" ]; then
 # The user's own servers: nothing answers on this port, so there must be no launch and no direct route.
 list="$B/Library/Application Support/VaultCage/servers"; net="$B/VaultCage.app/Contents/Resources/net.sb"
 echo nobody@127.0.0.1:1 > "$list"; refused "no server answers" "no connection to your servers"
 defaults write $ID cageInternet -bool true; refused "no server answers, internet on" "no connection to your servers"; defaults delete $ID cageInternet
 if ! /usr/bin/nc -z 127.0.0.1 18960 2>/dev/null; then "$B/VaultCage.app/Contents/Resources/only-servers.command" >/dev/null 2>"$B/err"; [ $? != 0 ] && grep -q "Open VaultCage" "$B/err"; ok $? "without the cage: the app is closed, no launch"; fi
 echo '-oProxyCommand=x' > "$list"; refused "damaged list" "cannot be read"
 rm "$list"
 out(){ /usr/bin/sandbox-exec -D PORT=$PROXY -D AGENT=/nonexistent -D CONFIG="${list%/*}" -f "$net" "$@"; }
 shut(){ local t=$1; shift; "$@" >/dev/null 2>&1; local o=$?; out "$@" >/dev/null 2>&1; [ $? != 0 ] && [ $o = 0 ]; ok $? "denied without the cage: $t"; }
 out /bin/sh -c "/usr/bin/curl -fsS -m 5 --noproxy '*' -o /dev/null http://127.0.0.1:$PROXY/"; ok $? "allowed without the cage: the tunnel"
 shut "another local service, from a child program" /bin/sh -c "/usr/bin/curl -fsS -m 5 --noproxy '*' -o /dev/null http://127.0.0.1:$OTHER/"
 shut "website by address (UDP)" python3 -c 'import socket;s=socket.socket(2,2);s.connect(("192.0.2.1",53));s.send(b"x")'
 shut "changing the list of servers" /usr/bin/touch "${list%/*}/x"
fi
[ -z "$2" ] || . "$2"
exit $F
