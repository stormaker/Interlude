#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -swift-version 5 -parse-as-library -D FOCUS_MUSIC_TEST native/FocusMusic.swift scripts/tests/FocusMusicTests.swift -framework AVFoundation -o build/focus-music-tests
build/focus-music-tests
