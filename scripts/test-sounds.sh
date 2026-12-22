#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
python3 - <<'PY'
from pathlib import Path
source=Path('native/ReminderSounds.swift').read_text().split('struct ReminderSoundSettingsView: View {')[0]
Path('build/ReminderSoundModel.swift').write_text(source)
PY
xcrun swiftc -swift-version 5 -parse-as-library build/ReminderSoundModel.swift scripts/tests/ReminderSoundTests.swift -o build/sound-tests
build/sound-tests
