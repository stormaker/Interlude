#!/usr/bin/env python3
"""Exercise the linked Swift -> C ABI -> Rust app using isolated files."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

binary = Path(__file__).resolve().parents[1] / 'dist/Interlude.app/Contents/MacOS/Interlude'

def launch(folder):
    return subprocess.Popen([str(binary), '--cli'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            text=True, env={**os.environ, 'INTERLUDE_DATA_DIR': str(folder)})

def call(proc, command):
    proc.stdin.write(json.dumps(command) + '\n')
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, 'App exited before responding'
    result = json.loads(line)
    assert not result.get('error'), result
    return result

with tempfile.TemporaryDirectory(prefix='interlude-smoke-') as tmp:
    base = Path(tmp)
    (base / 'shared').mkdir()
    one = launch(base / 'one')
    initial = call(one, {'cmd': 'snapshot'})
    assert initial['settings']['focus_minutes'] == 30
    call(one, {'cmd': 'settings', 'focus_minutes': 1, 'break_minutes': 2, 'theme': 'ocean'})
    started = call(one, {'cmd': 'start', 'task': '=1+1 測試'})
    assert started['timer']['status'] == 'running'
    time.sleep(1.1)
    paused = call(one, {'cmd': 'pause'})
    assert paused['timer']['status'] == 'paused'
    stopped = call(one, {'cmd': 'stop'})
    assert len(stopped['sessions']) == 1
    record = stopped['sessions'][0]
    renamed_name = '=1+1 測試（已改名）'
    renamed = call(one, {'cmd': 'rename', 'id': record['id'], 'name': renamed_name, 'expected_name': record['task']})
    assert renamed['sessions'][0]['task'] == renamed_name
    assert renamed['sessions'][0]['active_seconds'] == record['active_seconds']
    call(one, {'cmd': 'export', 'path': str(base/'export.csv'), 'format': 'csv'})
    call(one, {'cmd': 'export', 'path': str(base/'export.json'), 'format': 'json'})
    call(one, {'cmd': 'sync', 'folder': str(base/'shared')})
    call(one, {'cmd': 'sync'})
    for _ in range(6):
        backed = call(one, {'cmd': 'backup', 'force': True})
    assert len(backed['backups']) == 5
    assert len(list((base/'shared'/'Interlude-backups').glob('*.json'))) == 5
    for entry in backed['backups']:
        copy = json.loads(Path(entry['path']).read_text())
        assert copy['kind'] == 'interlude-full-backup'
        assert copy['sessions'][0]['task'] == renamed_name
        assert copy['base_sessions'][0]['task'] == record['task']
        assert len(copy['name_edits']) == 1
    one.stdin.close()
    assert one.wait(timeout=10) == 0
    csv = (base/'export.csv').read_text(encoding='utf-8-sig')
    assert "'=1+1" in csv, csv
    assert json.loads((base/'export.json').read_text())
    two = launch(base/'two')
    merged = call(two, {'cmd': 'sync', 'folder': str(base/'shared')})
    assert len(merged['sessions']) == 1
    assert merged['sessions'][0]['task'] == renamed_name
    again = call(two, {'cmd':'sync'})
    assert len(again['sessions']) == 1
    two.stdin.close()
    assert two.wait(timeout=10) == 0
    one = launch(base/'one')
    recovered = call(one, {'cmd':'snapshot'})
    assert recovered['settings']['theme'] == 'ocean'
    assert len(recovered['sessions']) == 1
    assert recovered['sessions'][0]['task'] == renamed_name
    one.stdin.close()
    assert one.wait(timeout=10) == 0
    quick = launch(base/'quick-break')
    initial = call(quick, {'cmd':'snapshot'})
    rest = call(quick, {'cmd':'start_break', 'expected_id':initial['timer']['id']})
    assert rest['timer']['phase'] == 'break' and rest['timer']['target_seconds'] == 300
    assert rest['timer']['status'] == 'running' and not rest['sessions']
    same = call(quick, {'cmd':'start_break', 'expected_id':rest['timer']['id']})
    assert same['timer']['id'] == rest['timer']['id']
    call(quick, {'cmd':'suspend'})
    quick.stdin.close()
    assert quick.wait(timeout=10) == 0
    print('PASS: linked app timer, pause, persisted settings/record, CSV/JSON export, CAS rename, two-device name merge, repeat sync 5-copy full-history rotation and direct 5-minute break')
