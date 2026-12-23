#!/bin/bash
# The block for the whole Mac. The first part works on a copy of the hosts file. The second changes
# this Mac for a minute, so it runs only on a GitHub runner, which is thrown away afterwards.
F=0; ok(){ if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; F=1; fi; }
here=$(cd "$(dirname "$0")" && pwd); B=$(mktemp -d /private/tmp/vc-block.XXXXXX); trap 'rm -r "$B"' EXIT
bash -n "$here/block.sh"; ok $? "block: syntax"
printf '127.0.0.1 localhost\n1.2.3.4 mine\n' > "$B/hosts"; cp "$B/hosts" "$B/before"
for i in 1 2; do HOSTS_FILE="$B/hosts" bash "$here/block.sh" hosts-on; done
[ "$(grep -c 'api.anthropic.com$' "$B/hosts")" = 2 ]; ok $? "block: names are added once"
HOSTS_FILE="$B/hosts" bash "$here/block.sh" hosts-off; cmp -s "$B/hosts" "$B/before"; ok $? "block: the hosts file is as before"
bash "$here/block.sh" install "/tmp/x"; [ $? = 2 ]; ok $? "block: a strange path is refused"
[ "$GITHUB_ACTIONS" = true ] && sudo -n true || exit $F
list="$B/VaultCage/servers"; mkdir "${list%/*}"; echo me@host > "$list"; cp /etc/hosts "$B/before"
go(){ curl -q -sS --noproxy '*' -m 8 -o /dev/null "$@" 2>/dev/null; }
address=(--resolve api.anthropic.com:443:160.79.104.10 https://api.anthropic.com/)
go https://api.anthropic.com/; ok $? "control: Claude is reachable directly"
go "${address[@]}"; ok $? "control: reachable by address"
sudo bash "$here/block.sh" install "$list"; ok $? "block: installed"
for i in $(seq 20); do grep -q 'END VaultCage' /etc/hosts && break; sleep .5; done; sleep 2
go https://api.anthropic.com/; [ $? != 0 ]; ok $? "denied to any program: Claude by name"
go "${address[@]}"; [ $? != 0 ]; ok $? "denied to any program: Claude by address"
go https://github.com/; ok $? "allowed: other websites"
scutil --proxy | grep -q 18960/proxy.pac; ok $? "apps are sent to VaultCage"
: > "$list"; for i in $(seq 40); do [ -e /Library/LaunchDaemons/local.vaultcage.block.plist ] || break; sleep .5; done; sleep 2
go https://api.anthropic.com/; ok $? "empty list: reachable again"
go "${address[@]}"; ok $? "empty list: reachable by address"
cmp -s /etc/hosts "$B/before"; ok $? "empty list: the hosts file is as before"
! scutil --proxy | grep -q 18960 && [ ! -e /Library/PrivilegedHelperTools/local.vaultcage.block ]; ok $? "empty list: nothing is left"
exit $F
