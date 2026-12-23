#!/bin/sh
# Test and build VaultCage.app into dist/. Needs Go 1.24+ and the Xcode command line tools.
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/tmp}/vaultcage-build.XXXXXX")
trap 'rm -r "$work"' EXIT
app="$work/VaultCage.app"
mac="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$mac" "$resources" dist
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
go vet ./...
go test -count=1 ./...
swiftc mac/Text.swift mac/AutoLock.swift mac/TestAutoLock.swift -o "$work/test-auto"
"$work/test-auto"
sh mac/test-launch.sh
bash mac/test-block.sh
swiftc -target arm64-apple-macosx14.0 mac/Icon.swift -o "$work/icon"
"$work/icon" "$work" "$resources/VaultCage.icns"
cp Info.plist "$app/Contents/Info.plist"
cp LICENSE strings.json "$resources/"
for agent in claude codex; do
  install -m 755 mac/launch.command "$resources/$agent.command"
done
install -m 755 mac/cage.command "$resources/cage.command"
install -m 644 mac/cage.sb "$resources/cage.sb"
install -m 755 mac/only-servers.command "$resources/only-servers.command"
install -m 755 mac/block.sh "$resources/block.sh"
install -m 644 mac/net.sb "$resources/net.sb"
CGO_ENABLED=0 GOARCH=arm64 go build -buildvcs=false -trimpath -ldflags="-s -w" -o "$mac/avctl" .
cp mac/VaultCage.swift "$work/main.swift"
swiftc -target arm64-apple-macosx14.0 -O mac/Text.swift mac/AutoLock.swift "$work/main.swift" -o "$mac/VaultCage"
codesign --force --sign - --timestamp=none "$mac/avctl"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
sh mac/test-menu.sh "$mac/VaultCage"
bash mac/test-cage.sh "$app"
out="dist/VaultCage-$version-mac-arm64.zip"
[ ! -e "$out" ] || { echo "$out already exists" >&2; exit 1; }
ditto -c -k --keepParent "$app" "$out"
(cd dist && shasum -a 256 "${out#dist/}" > "${out#dist/}.sha256")
echo "Built $out"
