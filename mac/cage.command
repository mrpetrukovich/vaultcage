#!/bin/zsh -f
# Run Claude Code inside a macOS sandbox that opens only the encrypted storage.
# With arguments, run that command in the same cage (used by the tests).
set -u
here=${0:A:h}
ctl=${here:h}/MacOS/avctl
say(){ "$ctl" "--say=$1" 2>/dev/null || print -r -- "$1"; }   # in the language of the user
fail(){ print -ru2 -- "$(say 'The cage did not start:') $(say "$1") ${2:-}"; exit 1; }
id=$(/usr/bin/plutil -extract CFBundleIdentifier raw "${here:h}/Info.plist") || fail 'Info.plist is missing'
vault=$("$ctl" --root) && vault=$(builtin cd -P -- "$vault" 2>/dev/null && pwd -P) || fail 'no vault'
"$ctl" --verify || exit 1
builtin cd -P -- "$vault" || fail 'the vault is unavailable'

claude=
for file in ~/.local/bin/claude /opt/homebrew/bin/claude /usr/local/bin/claude; do
  [[ -x $file ]] && { claude=${file:A}; break; }
done
[[ -n $claude ]] || fail 'Claude Code was not found'

# The route to Anthropic: the local proxy already set up for Claude, otherwise direct.
proxy=$(/usr/bin/plutil -extract env.HTTPS_PROXY raw ~/.claude/settings.json 2>/dev/null) || proxy=${HTTPS_PROXY:-${https_proxy:-}}
port=0
if [[ -n $proxy ]]; then
  [[ $proxy =~ '^http://(127\.0\.0\.1|localhost):([0-9]+)/?$' ]] || fail 'the Claude proxy is not on this Mac; this is not supported yet'
  port=$match[2]
fi
internet=$(/usr/bin/defaults read "$id" cageInternet 2>/dev/null) || internet=0
open=0; [[ $internet == 1 || $port == 0 ]] && open=1
# With the user's own servers there is no other route: the sandbox opens only the tunnel.
servers=$("$ctl" --servers) || fail 'the list of servers cannot be read'
if [[ -n $servers ]]; then
  open=0 mode=claude; [[ $internet == 1 ]] && mode=all
  exec {tunnel}< <("$ctl" "--tunnel=$mode:$$")
  read -r port server <&$tunnel && [[ $port == <1-65535> ]] || fail 'no connection to your servers'
  exec {tunnel}<&-
  proxy=http://127.0.0.1:$port
fi

home=$vault/.agent
[[ ! -L $home && ! -L $home/tmp ]] || fail 'the .agent folder was replaced by a link'
/bin/mkdir -p -m 700 "$home/tmp" || fail 'no space for the agent settings'

# Files the user later runs outside the cage must not be changed from inside it.
quote(){ local s=${1//\\/\\\\}; print -r -- "\"${s//\"/\\\"}\""; }
protect=("$vault"/{.claude,.mcp.json,.envrc,CLAUDE.md,CLAUDE.local.md,AGENTS.md,.codex})
# Git runs commands named in its own settings.
if [[ -d $vault/.git ]]; then protect+=("$vault"/.git/{config,config.worktree,hooks}); else protect+=("$vault/.git"); fi
list=~/Library/Application\ Support/VaultCage/cage-readonly
if [[ -e $list ]]; then
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -z $line ]] && continue
    [[ $line != /* && /$line/ != */(.|..)/* && -e $vault/$line ]] || fail 'invalid line in cage-readonly:' "$line"
    protect+=("$vault/$line" "${${:-$vault/$line}:A}")
  done < "$list" || fail 'cage-readonly cannot be read'
fi
rules=$(<"$here/cage.sb") || fail 'cage.sb is missing'
for file in $protect; do
  [[ $file == $vault/* ]] || continue
  rules+=$'\n'"(deny file-write* (subpath $(quote "$file")))"
  # Renaming a parent folder would otherwise move the protected files away.
  dir=${file:h}
  while [[ $dir == $vault/* ]]; do
    rules+=$'\n'"(deny file-write-unlink (literal $(quote "$dir")))"
    dir=${dir:h}
  done
done

user=$(/usr/bin/id -un)
environment=(HOME="$home" USER="$user" LOGNAME="$user" SHELL=/bin/zsh TERM="${TERM:-xterm-256color}"
  LANG="${LANG:-en_US.UTF-8}" COLORTERM="${COLORTERM:-}" TERM_PROGRAM="${TERM_PROGRAM:-}"
  TMPDIR="$home/tmp" CLAUDE_CODE_TMPDIR="$home/tmp" DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
  PATH="$home/.local/bin:/opt/homebrew/bin:/usr/local/bin:$(/usr/bin/xcode-select -p 2>/dev/null)/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin")
if (( port )); then
  # These sites go direct when the internet is allowed; everything else still goes to the proxy.
  direct=localhost,127.0.0.1,::1
  (( open )) && direct+=,github.com,.github.com,.githubusercontent.com,gitlab.com,bitbucket.org,registry.npmjs.org,.npmjs.org,.yarnpkg.com,pypi.org,.pythonhosted.org,crates.io,.crates.io,.golang.org,rubygems.org,.debian.org,ghcr.io,formulae.brew.sh,example.com
  environment+=(HTTP_PROXY=$proxy HTTPS_PROXY=$proxy http_proxy=$proxy https_proxy=$proxy NO_PROXY=$direct no_proxy=$direct)
fi
if [[ $# == 0 ]]; then
  set -- "$claude"
  print -r -- "$(say 'Cage. The agent sees only this folder:') $vault"
  if [[ -n $servers ]]; then
    print -r -- "$(say 'Network: only through your server') $server"
    [[ $internet == 1 ]] && say 'Internet: open to all websites'
  elif (( open )); then say 'Internet: open to all websites'; else print -r -- "$(say 'Internet: only through the proxy') $proxy"; fi
  if [[ $open == 1 && $internet != 1 ]]; then
    say 'This Mac has no local proxy, so the cage opens all websites although “Internet in the Cage” is off.'
    read -r "?$(say 'Enter: continue, Ctrl-C: cancel') " || exit 1
  fi
fi
[[ $1 == claude ]] && { shift; set -- "$claude" "$@"; }
# An empty environment keeps keys exported in the user's shell out of the cage.
terminal=$(/usr/bin/tty) || terminal=/dev/null
exec /usr/bin/env -i "${environment[@]}" /usr/bin/sandbox-exec -D VAULT="$vault" -D CLAUDE="${claude:h}" -D PORT="$port" -D OPEN="$open" -D TTY="$terminal" -p "$rules" "$@"
