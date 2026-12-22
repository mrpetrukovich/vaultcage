#!/bin/zsh -f
# Run Claude Code inside a macOS sandbox that opens only the encrypted storage.
# With arguments, run that command in the same cage (used by the tests).
set -u
fail(){ print -u2 "Клетка не запущена: $1"; exit 1; }
here=${0:A:h}
ctl=${here:h}/MacOS/avctl
id=$(/usr/bin/plutil -extract CFBundleIdentifier raw "${here:h}/Info.plist") || fail "нет Info.plist"
vault=$("$ctl" --root) && vault=$(builtin cd -P -- "$vault" && pwd -P) || fail "нет хранилища"
"$ctl" --verify || exit 1
builtin cd -P -- "$vault" || fail "хранилище недоступно"

claude=
for file in ~/.local/bin/claude /opt/homebrew/bin/claude /usr/local/bin/claude; do
  [[ -x $file ]] && { claude=${file:A}; break; }
done
[[ -n $claude ]] || fail "Claude Code не найден"

# The route to Anthropic: the local proxy already set up for Claude, otherwise direct.
proxy=$(/usr/bin/plutil -extract env.HTTPS_PROXY raw ~/.claude/settings.json 2>/dev/null) || proxy=${HTTPS_PROXY:-${https_proxy:-}}
port=0
if [[ -n $proxy ]]; then
  [[ $proxy =~ '^http://(127\.0\.0\.1|localhost):([0-9]+)/?$' ]] || fail "прокси Claude не на этом Mac, такой случай пока не поддерживается"
  port=$match[2]
fi
route="только через прокси $proxy"
internet=$(/usr/bin/defaults read "$id" cageInternet 2>/dev/null) || internet=0
open=0; [[ $internet == 1 || $port == 0 ]] && { open=1; route=открыт; }

home=$vault/.agent
[[ ! -L $home && ! -L $home/tmp ]] || fail "папка .agent подменена ссылкой"
/bin/mkdir -p -m 700 "$home/tmp" || fail "нет места для настроек агента"

# Files the user later runs outside the cage must not be changed from inside it.
quote(){ local s=${1//\\/\\\\}; print -r -- "\"${s//\"/\\\"}\""; }
protect=("$vault"/{.claude,.mcp.json,.envrc,CLAUDE.md,CLAUDE.local.md,AGENTS.md,.codex})
# Git runs commands named in its own settings.
if [[ -d $vault/.git ]]; then protect+=("$vault"/.git/{config,config.worktree,hooks}); else protect+=("$vault/.git"); fi
list=~/Library/Application\ Support/VaultCage/cage-readonly
if [[ -e $list ]]; then
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -z $line ]] && continue
    [[ $line != /* && /$line/ != */(.|..)/* && -e $vault/$line ]] || fail "неверная строка в cage-readonly: $line"
    protect+=("$vault/$line" "${${:-$vault/$line}:A}")
  done < "$list" || fail "cage-readonly не читается"
fi
rules=$(<"$here/cage.sb") || fail "нет cage.sb"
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
  print "Клетка: агент видит только $vault. Интернет: $route."
  if [[ $open == 1 && $internet != 1 ]]; then
    print "На этом Mac нет локального прокси, поэтому клетка открывает выход на все сайты, хотя галочка «Интернет в клетке» снята."
    read -r "?Enter — продолжить, Ctrl-C — отменить: " || exit 1
  fi
fi
[[ $1 == claude ]] && { shift; set -- "$claude" "$@"; }
# An empty environment keeps keys exported in the user's shell out of the cage.
terminal=$(/usr/bin/tty) || terminal=/dev/null
exec /usr/bin/env -i "${environment[@]}" /usr/bin/sandbox-exec -D VAULT="$vault" -D CLAUDE="${claude:h}" -D PORT="$port" -D OPEN="$open" -D TTY="$terminal" -p "$rules" "$@"
