#!/bin/sh
# Use a throwaway bundle with a deterministic state provider. No GUI or real mounts.
set -eu
binary=${1:?expected compiled VaultCage executable}
tmp=$(mktemp -d "${TMPDIR:-.}/av-menu.XXXXXX")
trap 'rm -r "$tmp"' EXIT
base=$(cd "$tmp" && pwd -P)
home="$base/home"
mkdir -p "$home/Vault" "$home/Vault-backup"
app="$home/Vault-backup/VaultCage.app"
mac="$app/Contents/MacOS"
mkdir -p "$mac"
cp Info.plist "$app/Contents/"
install -m 755 "$binary" "$mac/VaultCage"
cat > "$mac/avctl" <<'STUB'
#!/bin/sh
[ "$1" = --state ] || exit 1
printf '%s\n' "$STATE"
STUB
chmod 755 "$mac/avctl"
check(){
  code=0
  result=$(env -i HOME="$home" PATH=/usr/bin:/bin STATE="$1" "$mac/VaultCage" --menu-check) || code=$?
  test "$code" = "$2" && test "$result" = "$3" || { echo "FAIL $4 ($code $result)"; exit 1; }
  echo "PASS $4"
}
check '{"ready":false,"external":false}' 0 MENU_LOCATION_OK "closed image, app outside"
check '{"ready":true,"external":true}' 0 MENU_LOCATION_OK "mounted image, app outside"
check '{"ready":true,"external":false}' 3 MOVE_OUT "mounted image, another spelling of same volume"
check '{"ready":false,"external":false,"pendingMount":true}' 0 MENU_LOCATION_OK "attached without mount, app outside"
mv "$app" "$home/Vault/"
mac="$home/Vault/VaultCage.app/Contents/MacOS"
check 'unavailable' 3 MOVE_OUT "inside Vault, no state"
check '{"ready":true,"external":false}' 3 MOVE_OUT "inside Vault, mounted"
