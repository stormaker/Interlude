#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun swiftc -swift-version 5 -parse-as-library native/Localization.swift scripts/tests/LocaleCatalogTests.swift -o build/locale-tests
build/locale-tests
python3 - <<'PY'
import json,re
from pathlib import Path
catalog=json.loads(Path('native/Resources/Localization/zh-Hant.json').read_text())
missing=set()
for p in Path('native').glob('*.swift'):
    for key in re.findall(r'\btr\("([^"\\]*)"',p.read_text()):
        if key not in catalog: missing.add((p.name,key))
assert not missing, sorted(missing)
print('Native explicit translation keys are covered')
PY
