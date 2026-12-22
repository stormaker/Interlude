#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
CARGO_BIN="${CARGO:-$HOME/.cargo/bin/cargo}"
if ! [ -x "$CARGO_BIN" ]; then CARGO_BIN="$(command -v cargo)"; fi
"$CARGO_BIN" build --manifest-path core/Cargo.toml --release --locked
APP="$PWD/dist/Interlude.app"
rm -rf "$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build
xcrun swiftc -swift-version 5 -parse-as-library -O -target "$(uname -m)-apple-macosx13.0" native/*.swift \
  core/target/release/libinterlude_core.a -framework AVFoundation -framework SwiftUI -framework AppKit -framework UserNotifications \
  -framework Security -framework SystemConfiguration -o "$APP/Contents/MacOS/Interlude"
cp native/Info.plist "$APP/Contents/Info.plist"
cp -R native/Resources/Icons "$APP/Contents/Resources/"
cp -R native/Resources/Music "$APP/Contents/Resources/"
cp -R native/Resources/Localization "$APP/Contents/Resources/"
cp native/Resources/Sounds/*.aiff "$APP/Contents/Resources/"
cp design/Interlude-icon.svg "$APP/Contents/Resources/Interlude.svg"
# macOS alert sounds belong to Apple: play them from /System/Library/Sounds, never bundle them.
for sound in /System/Library/Sounds/*.aiff; do
  if [ -e "$APP/Contents/Resources/$(basename "$sound")" ]; then
    echo "System sound must not be bundled: $(basename "$sound")" >&2
    exit 1
  fi
done
if [ -f scripts/icon.swift ]; then
  xcrun swift scripts/icon.swift "$PWD/build/Interlude.iconset" "$PWD/design/Interlude-icon.svg"
  iconutil -c icns build/Interlude.iconset -o "$APP/Contents/Resources/Interlude.icns"
fi
codesign --force --sign - --identifier art.interlude.desktop "$APP"
codesign --verify --deep --strict "$APP"
printf 'Built: %s\n' "$APP"
