#!/bin/sh
# Launch scripts with stub clients. No real CLI, startup files or network.
set -eu
tmp=$(mktemp -d "${TMPDIR:-.}/test launch.XXXXXX")
trap 'rm -r "$tmp"' EXIT
base=$(cd "$tmp" && pwd -P)
mkdir -p "$base/Contents/MacOS" "$base/Contents/Resources" "$base/Vault"
cat > "$base/.zshrc" <<'STUB'
export CLAUDE_CONFIG_DIR=existing CODEX_HOME=existing
claude(){ print "claude:$#:${PWD:t}:$CLAUDE_CONFIG_DIR"; }
codex(){ print "codex:$#:${PWD:t}:$CODEX_HOME"; }
STUB
cat > "$base/Contents/MacOS/avctl" <<'STUB'
#!/bin/sh
case "$1" in
  --root) echo "$HOME/Vault" ;;
  --verify) test "$BLOCK" = no ;;
  --servers) printf %s "$SERVERS" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$base/Contents/MacOS/avctl"
for mode in claude codex; do
 script="$base/Contents/Resources/$mode.command"
 install -m 755 mac/launch.command "$script"
 test "$(env -i HOME="$base" ZDOTDIR="$base" BLOCK=no PATH=/bin:/usr/bin "$script")" = "$mode:0:Vault:existing"
 if env -i HOME="$base" ZDOTDIR="$base" BLOCK=all PATH=/bin:/usr/bin "$script"; then echo "FAIL $mode"; exit 1; fi
 echo "PASS $mode: folder, environment, denied on failed check"
done
printf '#!/bin/sh\necho limited\n' > "$base/Contents/Resources/only-servers.command"; chmod +x "$base/Contents/Resources/only-servers.command"
for pair in claude=limited codex=codex:0:Vault:existing; do
 test "$(env -i HOME="$base" ZDOTDIR="$base" BLOCK=no SERVERS=me@host PATH=/bin:/usr/bin "$base/Contents/Resources/${pair%%=*}.command")" = "${pair#*=}"
done
echo "PASS with servers: claude starts only under the network limit"
install -m 755 mac/launch.command "$base/Contents/Resources/other.command"
if env -i HOME="$base" ZDOTDIR="$base" BLOCK=no PATH=/bin:/usr/bin "$base/Contents/Resources/other.command"; then echo "FAIL unknown"; exit 1; fi
echo "PASS unknown script name rejected"
