#!/bin/bash
# Runs as root (launchd). While the user's list of servers is not empty, no program on this Mac
# reaches Claude directly: not the desktop app, a browser, an editor or a command. The way through
# VaultCage stays open. An empty or missing list removes everything this script has changed.
#   block.sh install LIST   copy itself and start with the Mac
#   block.sh run LIST       what launchd starts
PATH=/usr/bin:/bin:/usr/sbin:/sbin
label=local.vaultcage.block
program=/Library/PrivilegedHelperTools/$label
plist=/Library/LaunchDaemons/$label.plist
anchor=com.apple/250.VaultCage
pac=http://127.0.0.1:18960/proxy.pac
hosts=${HOSTS_FILE:-/etc/hosts}   # another file only in tests
list=$2
names="anthropic.com www.anthropic.com api.anthropic.com console.anthropic.com docs.anthropic.com statsig.anthropic.com
mcp-proxy.anthropic.com cdn.anthropic.com s-cdn.anthropic.com claude.ai www.claude.ai downloads.claude.ai claude.com
www.claude.com platform.claude.com code.claude.com support.claude.com docs.claude.com claudeusercontent.com
www.claudeusercontent.com claudemcpcontent.com http-intake.logs.us5.datadoghq.com browser-intake-us5-datadoghq.com
o1158394.ingest.us.sentry.io"

hosts_off() {
  grep -q '^# BEGIN VaultCage$' "$hosts" && grep -q '^# END VaultCage$' "$hosts" || return 0
  sed '/^# BEGIN VaultCage$/,/^# END VaultCage$/d' "$hosts" > "$hosts.vaultcage" && cat "$hosts.vaultcage" > "$hosts"
  rm -f "$hosts.vaultcage"
}
hosts_on() {
  grep -q '^# END VaultCage$' "$hosts" && return 1
  [ -z "$(tail -c 1 "$hosts")" ] || echo >> "$hosts"
  { echo '# BEGIN VaultCage'; for name in $names; do echo "0.0.0.0 $name"; echo ":: $name"; done; echo '# END VaultCage'; } >> "$hosts"
}
flush() { dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null; }

# Safari, the desktop app and others ask the system for a proxy. A proxy set by a VPN is left alone:
# then these programs have no way to Claude at all, which is still not a direct one.
proxy_state() {
  service=$(echo 'show State:/Network/Global/IPv4' | scutil | awk '/PrimaryService/{print $3}')
  key=State:/Network/Service/$service/Proxies
  [ -n "$service" ] && current=$(echo "show $key" | scutil)
}
proxy_on() {
  proxy_state || return
  case $current in *"No such key"*) ;; *) return ;; esac
  printf 'd.init\nd.add ProxyAutoConfigEnable # 1\nd.add ProxyAutoConfigURLString %s\nd.add ExcludeSimpleHostnames # 1\nset %s\n' "$pac" "$key" | scutil
}
proxy_off() {
  proxy_state || return
  case $current in *"$pac"*) echo "remove $key" | scutil ;; esac
}

case $1 in
install)
  case $list in /*/VaultCage/servers) ;; *) exit 2 ;; esac
  case $list in *[\<\>\&]*) exit 2 ;; esac
  mkdir -p /Library/PrivilegedHelperTools
  launchctl bootout system/$label 2>/dev/null
  install -o root -g wheel -m 755 "$0" "$program" || exit 1
  cat > "$plist" <<P || exit 1
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>$program</string><string>run</string><string>$list</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict></plist>
P
  chown root:wheel "$plist" && chmod 644 "$plist"
  for try in 1 2 3 4 5; do launchctl bootstrap system "$plist" 2>/dev/null && exit 0; sleep 1; done
  exit 1 ;;
run)
  token=$(pfctl -E 2>&1 | awk '/Token/{print $3}')
  while [ -s "$list" ]; do
    # Repeated: another program may reload the firewall or rewrite the file.
    printf 'block return out quick inet proto { tcp udp } to 160.79.104.0/23\nblock return out quick inet6 proto { tcp udp } to 2607:6bc0::/48\n' | pfctl -a $anchor -f - 2>/dev/null
    hosts_on && flush
    proxy_on
    sleep 5
  done
  pfctl -a $anchor -F all 2>/dev/null
  [ -z "$token" ] || pfctl -X "$token" 2>/dev/null
  hosts_off; flush; proxy_off
  rm -f "$plist" "$program"
  launchctl bootout system/$label
  exit 0 ;;
hosts-on) hosts_on ;;
hosts-off) hosts_off ;;
*) exit 2 ;;
esac
