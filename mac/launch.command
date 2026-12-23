#!/bin/zsh -f
# Run the existing interactive function or command from the root of the storage.
case ${0:t} in
  claude.command|codex.command) mode=${0:t:r} ;;
  *) exit 2 ;;
esac
exec /bin/zsh -ilc '
  root=$("$1" --root) || exit 1
  builtin cd -P -- "$root" || exit 1
  [[ "$PWD" == "$root" ]] || exit 1
  "$1" --verify || exit 1
  case "$2" in
    claude)
      servers=$("$1" --servers) || exit 1
      if [[ -n $servers ]]; then "$3"; else claude; fi ;;
    codex) codex ;;
  esac
' VaultCage "${0:A:h:h}/MacOS/avctl" "$mode" "${0:A:h}/only-servers.command"
