#!/bin/zsh -f
# Run Claude Code so that it and every program it starts reach only the user's servers.
# ~/.zshrc calls this for "claude" while the list in "Servers…" is not empty.
ctl=${0:A:h:h}/MacOS/avctl
say(){ "$ctl" "--say=$1" 2>/dev/null || print -r -- "$1"; }
fail(){ print -ru2 -- "$(say "$1")"; exit 1; }
claude=
for file in ~/.local/bin/claude /opt/homebrew/bin/claude /usr/local/bin/claude; do
  [[ -x $file ]] && { claude=$file; break; }
done
[[ -n $claude ]] || fail 'Claude Code was not found'
port=18960
/usr/bin/nc -z -w 2 127.0.0.1 $port 2>/dev/null || fail 'Claude goes only through your servers. Open VaultCage and start Claude again.'
url=http://127.0.0.1:$port none=localhost,127.0.0.1,::1
export HTTP_PROXY=$url HTTPS_PROXY=$url http_proxy=$url https_proxy=$url NO_PROXY=$none no_proxy=$none NODE_USE_ENV_PROXY=1
export GIT_SSH_COMMAND="ssh -o ProxyCommand=\"/usr/bin/nc -X connect -x 127.0.0.1:$port %h %p\""
config=~/Library/Application\ Support/VaultCage
exec /usr/bin/sandbox-exec -D PORT=$port -D AGENT="${${SSH_AUTH_SOCK:-/nonexistent}:A}" -D CONFIG="${config:A}" -f "${0:A:h}/net.sb" "$claude" "$@"
