#!/bin/zsh -f
# Run the existing interactive function or command from the root of the storage.
case ${0:t} in
  claude.command|codex.command) mode=${0:t:r} ;;
  *) exit 2 ;;
esac
ctl=${0:A:h:h}/MacOS/avctl
say(){ "$ctl" "--say=$1" 2>/dev/null || print -r -- "$1"; }
fail(){ print -ru2 -- "$(say "$1")"; exit 1; }
sandbox=() port=
if [[ $mode == claude ]]; then
  servers=$("$ctl" --servers) || fail 'the list of servers cannot be read'
  if [[ -n $servers ]]; then
    exec {tunnel}< <("$ctl" "--tunnel=all:$$")
    read -r port server <&$tunnel && [[ $port == <1-65535> ]] || fail 'no connection to your servers'
    exec {tunnel}<&-
    print -r -- "$(say 'Network: only through your server') $server"
    config=~/Library/Application\ Support/VaultCage
    sandbox=(/usr/bin/sandbox-exec -D PORT=$port -D AGENT="${${SSH_AUTH_SOCK:-/nonexistent}:A}" -D CONFIG="${config:A}" -f "${0:A:h}/net.sb")
  fi
fi
exec $sandbox /bin/zsh -ilc '
  root=$("$1" --root) || exit 1
  builtin cd -P -- "$root" || exit 1
  [[ "$PWD" == "$root" ]] || exit 1
  "$1" --verify || exit 1
  set --  "$2" "$3"
  if [[ -n $2 ]]; then
    url=http://127.0.0.1:$2 none=localhost,127.0.0.1,::1
    export HTTP_PROXY=$url HTTPS_PROXY=$url ALL_PROXY=$url http_proxy=$url https_proxy=$url all_proxy=$url NO_PROXY=$none no_proxy=$none
    export GIT_SSH_COMMAND="ssh -o ProxyCommand=\"/usr/bin/nc -X connect -x 127.0.0.1:$2 %h %p\""
    # Settings of the user may name another proxy; these win.
    claude --settings "{\"env\":{\"HTTP_PROXY\":\"$url\",\"HTTPS_PROXY\":\"$url\",\"http_proxy\":\"$url\",\"https_proxy\":\"$url\",\"NO_PROXY\":\"$none\",\"no_proxy\":\"$none\"}}"
    exit
  fi
  case "$1" in
    claude) claude ;;
    codex) codex ;;
  esac
' VaultCage "$ctl" "$mode" "$port"
