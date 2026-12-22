#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
APP="$PWD/dist/Interlude.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")
ARCH="$(uname -m)"
IMAGE="$PWD/dist/Interlude-$VERSION-b$BUILD-$ARCH.dmg"
if [ -e "$IMAGE" ]; then
  echo "Release image already exists; increase CFBundleVersion before packaging: $IMAGE" >&2
  exit 1
fi
STAGE="$(mktemp -d "$PWD/build/dmg-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
codesign --verify --deep --strict "$APP"
ditto "$APP" "$STAGE/Interlude.app"
ln -s /Applications "$STAGE/Applications"
cp design/Interlude-icon.svg "$STAGE/Interlude-icon.svg"
cat > "$STAGE/Read Me.txt" <<'TXT'
Interlude · 時中

將 Interlude.app 拖至 Applications 即可安裝。
Drag Interlude.app to Applications to install.

此為本機自用版本（Apple Silicon）；採用本機簽章，未做 Apple 公證。
This is a locally signed Apple Silicon personal build, not notarized by Apple.

紀錄位於 ~/Library/Application Support/Interlude/。
更新應用不會移除專注紀錄。介面語言、提示音等偏好也會保留。
TXT
hdiutil create -volname "Interlude $VERSION" -srcfolder "$STAGE" -format UDZO -fs HFS+ "$IMAGE"
hdiutil verify "$IMAGE"
(cd "$(dirname "$IMAGE")" && shasum -a 256 "$(basename "$IMAGE")") > "$IMAGE.sha256"
printf 'Packaged: %s\n' "$IMAGE"
