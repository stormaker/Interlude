# Interlude Rust core

`~/.cargo/bin/cargo test --manifest-path core/Cargo.toml --offline`

`~/.cargo/bin/cargo build --manifest-path core/Cargo.toml --release --offline`

Produces `target/release/libinterlude_core.a` for the macOS native UI and a `.dylib` for ABI smoke checks. Tests use isolated temporary directories. `interlude-cli` accepts one JSON command per input line and requires an explicit `INTERLUDE_DATA_DIR`.

## Native ABI

```c
char *interlude_call(const char *request);
void interlude_free(char *response);
```

The caller supplies a valid NUL-terminated UTF-8 request and releases each returned string exactly once. A global mutex serializes native calls. A held exclusive advisory `state.lock` prevents concurrent engines overwriting the same local store.

Every normal response includes:

- `settings`: `focus_minutes` (1–180), `break_minutes` (1–60), `theme` (`moss`, `ocean`, `apricot`, `rose`, `lavender`, `night`), `auto_next` bool, `sync_folder` string or null.
- `timer`: `phase` (`focus` / `break`), `status` (`idle` / `running` / `paused` / `awaiting_ack`), `id`, `remaining_seconds`, `active_seconds`, `target_seconds`, `task`.
- `sessions`: immutable records with UUID `id`, `task`, RFC3339 UTC `started_at` / `ended_at`, `active_seconds`, `target_seconds`, and `status` (`completed` / `interrupted`). UI may group by local date using timestamps.
- `sync_status`: human readable local folder operation status, never proof of remote cloud delivery.
- `event`: transition-only `focus_completed` or `break_completed`, if applicable.
- `error`: actionable operation failure; absent on success. Unreadable/corrupt initial storage returns only an error, preserving the file.

Commands all use top-level fields:

```json
{"cmd":"snapshot"}
{"cmd":"settings","focus_minutes":30,"break_minutes":5,"theme":"moss","auto_next":false}
{"cmd":"start","task":"產品設計"}
{"cmd":"pause"}
{"cmd":"resume"}
{"cmd":"suspend"}
{"cmd":"tick"}
{"cmd":"stop"}
{"cmd":"ack","expected_id":"UUID from current timer snapshot"}
{"cmd":"export","format":"csv","path":"/absolute/path/records.csv"}
{"cmd":"export","format":"json","path":"/absolute/path/records.json"}
{"cmd":"sync","folder":"/absolute/path/to/selected-folder"}
{"cmd":"sync"}
{"cmd":"sync","folder":null}
```

Call `tick` approximately every second. Notification acknowledgments must send the captured `expected_id`, which rejects a stale notification without advancing a newer round. Start/pause/resume/stop/ack are idempotent outside their applicable states. Completion records focus once and waits for confirmation. `ack` with auto-next starts another focus session; otherwise prepares idle break after focus, or idle focus after break. The user then starts that phase. Changing settings only changes the next round while running/paused/awaiting confirmation. No break time is included in focus records. Stop records interrupted focus time separately.

## Durability and inactive time

Default store: `~/Library/Application Support/Interlude/state.json`, overridden by `INTERLUDE_DATA_DIR`. Atomic temp write, fsync and rename protect saves. Unknown schema/corrupt files are rejected without replacing them. A running session is recovered paused, with only checkpointed active time: at most approximately 15 seconds since the last checkpoint may be lost on forced crash. State-changing commands persist immediately. Native UI must send `suspend` before sleep and app termination. A callback gap over 5 seconds conservatively pauses without counting the gap. Wall clock changes cannot alter elapsed focus time because elapsed accounting uses `Instant`.

## Export and folder synchronization

CSV contains UTF-8 BOM, quoted cells and spreadsheet formula-prefix guards. JSON exports versioned full immutable sessions. Export overwrites only the explicit selected target path atomically; the UI is responsible for the native save-panel overwrite confirmation.

Synchronization places one immutable `<uuid>.json` per session in the selected folder's `Interlude-records/`. It validates all remote records, rejects same-ID different-content conflicts with originals preserved, merges deterministically, and publishes new records with atomic no-replace hard links. Unsupported filesystems return a visible retryable error. Partial publication on IO failure is safe to retry. No deletion or session editing is implemented, so no tombstones are required. Settings and currently running timers are local only.

A directory in iCloud Drive or another synced drive can transport these files using its own sync client; “已合併到同步資料夾” means local merge/publish succeeded, not that another device has downloaded it. The native UI should offer manual retry and may periodically invoke sync. The engine never places its live state database on the cloud drive.

新增 `take_break`：請求必須攜帶 `expected_id`，當前須為focus/awaiting_ack；直接啟動當前設定的休息時長，不受auto_next影響，原專注完成紀錄保留。過期或重複請求拒絕，當前計時不重啟。

## Names and later edits

When a focus starts with an empty/whitespace task, the core chooses one of three original names for each local work hour 08:00–17:59 (30 distinct work-hour names). Other hours retain six-time pairs. The full table is in [default-names.md](../docs/specs/default-names.md).

UUID entropy selects a candidate; a repeated latest recorded title advances to the next candidate, wrapping around. The running timer stores backward-compatible `auto_named` metadata (old records default false), exposed in snapshots. Following automatic focus or manually starting the next focus after a break regenerates this title when native submits the unchanged generated title. A changed, explicit task name becomes user-owned and is retained. Existing historical blank titles are never automatically rewritten.

Historical records can be renamed with optimistic comparison:

```json
{"cmd":"rename","id":"existing session UUID","name":"新的專注名稱","expected_name":"exact current sessions[].task"}
```

`name` is trimmed and must contain 1–80 Unicode characters. Missing sessions, missing/stale `expected_name`, empty names and oversized names return errors with no rename persisted. A rename to the current name is an idempotent no-op. Native may display “未命名專注” for a blank task, but should submit the underlying `""` as `expected_name`.

Renames append immutable `name_edits` operations: `op_id`, `session_id`, `task`, `revision` (maximum observed session revision + 1), and RFC3339 UTC `edited_at`. Base session identity, task-at-capture, status, timing and duration never change. Snapshots and CSV resolve effective names; JSON backups include `sessions` (resolved), `base_sessions` (original immutable records), and all `name_edits`.

Folder sync unions `Interlude-name-edits/<op_id>.json` separately from base `Interlude-records/` using the same safe no-replace publisher. For concurrent edits to one session, max `(revision, op_id)` deterministically wins; all losing operations remain in the backup and sync folder. Same-op-ID differing contents are rejected with both files preserved. An edit's session UUID must be valid, but its base record may arrive later: valid unresolved edits remain stored without creating phantom sessions, then apply when the referenced base arrives. An unreadable/malformed edit blocks that sync operation and leaves prior local sessions/names intact. Existing state files without `name_edits` open with an empty list.

## Full historical backups (retaining five copies)

The selected `settings.sync_folder` also hosts an app-owned `Interlude-backups/` directory. This is separate from immutable `Interlude-records/` and `Interlude-name-edits/`: retention **never deletes focus records or edit operations**.

```json
{"cmd":"backup","force":false}
{"cmd":"backup","force":true}
{"cmd":"backup_status"}
```

- `backup` defaults `force` to false. A native scheduler may invoke it periodically and on launch; due time is persisted in local `last_backup_at`, `last_backup_id`, `last_backup_folder` metadata, so restarting the process does not create duplicate automatic copies. A new destination folder is immediately eligible. Otherwise a new automatic full copy is due after 1,800 seconds even if no records changed. Manual `force:true` creates a fresh full copy immediately. No native request accepts a supplied clock.
- Each backup first merges immutable record and name-edit streams, then writes a complete full-history snapshot. A corrupt or conflicting sync file prevents creation and preserves existing copies. Snapshots cover completed and interrupted historical focus records plus every rename operation, including pending operations whose base record has not arrived. The currently running partial round is local state, not a historical focus record.
- Payload: `kind:"interlude-full-backup"`, `schema_version:1`, UUID `id`, RFC3339 UTC `created_at`, effective-name `sessions`, immutable `base_sessions`, and full `name_edits`. Each filename is exactly its canonical UUID plus `.json`. Payload validation verifies the entire base history and edits, and checks that effective sessions exactly resolve from them. No additional checksum is claimed.
- Publishing uses an atomic no-replace link after a synced full-file write, followed by directory fsync. Only after the new copy is complete and local backup metadata has been saved does retention inspect all recognized valid backup copies, sort by parsed creation date then UUID, and remove copies after the newest five. Re-read byte equality is checked for every deletion candidate before deleting any. If retention fails, the newly completed copy and current record state remain preserved and a visible error is returned; there may temporarily be more than five copies.
- Unrelated filenames, malformed/unknown-schema JSON, symlinks and unrecognized files are retained unchanged. Read failures stop retention. Only recognized files in the app-owned backup namespace are eligible. Individual inventory files over 128 MiB produce an error instead of being deleted. Restore is not implemented.
- A local advisory `.backup.lock` in the namespace serializes local backup writers. Cloud drives do not provide a distributed lock across computers. Concurrent devices or delayed cloud arrivals can temporarily expose extra copies; a later successful backup applies the same deterministic retention. This does not remove record streams, and no cloud-delivery guarantee is made.

Every snapshot now includes cached `backups` (newest five entries), `backup_status`, `last_backup_at`, and `last_backup_id`. Each backup entry has `id`, `file_name`, absolute `path`, `created_at`, `session_count`, `name_edit_count`, and `byte_count`. Native code can use each path to inspect macOS ubiquitous-item upload metadata independently. Core success means the complete file is written to the selected local folder, **not** proof that iCloud uploaded it.

`backup_status` refreshes the local inventory without creating directories, writing state, deleting copies or triggering synchronization. Ordinary timer snapshots and ticks use the cache and never scan backup history. The cache refreshes on engine open, explicit status, and backup commands.

### Timer accounting during filesystem work

`sync`, `backup` and `backup_status` measure their administrative IO duration using monotonic `Instant`, add awake elapsed time to an active round once, and reset the timer sample point. A long filesystem operation therefore does not make the following timer tick falsely pause because of the five-second fallback gap safeguard. Completion remains capped at the target and emits one transition. On an administrative failure, settings and imported data roll back while real timer progress is retained; completed focus history is still saved. The native sleep observer must continue sending `suspend`; work is serialized while filesystem calls run.

### Next-round draft on acknowledgment

`ack` additionally accepts optional `next_task` for an upcoming round, alongside `expected_id`. It trims whitespace, rejects non-string input and task names above 4,096 bytes, and never changes already recorded history. An explicit changed draft is retained for idle-focus/start or immediate automatic focus. An empty draft gets a generated name; submitting an unchanged generated name preserves automatic naming behavior. The UI may impose the tighter 80-character editing limit.

### Completion durability and retries

Snapshots expose ephemeral `record_pending_save` (normally false). If focus completes while the local state file cannot be written, its immutable completed record remains in memory, the timer waits for acknowledgment, and the completion event is emitted once with `record_pending_save:true`. The native reminder must describe it as pending storage rather than already recorded. Every subsequent timer tick retries saving immediately, bypassing the ordinary 15-second checkpoint interval. Only a successful atomic state-file save clears the flag; repeated failures neither emit another completion event nor remove/duplicate the pending record. A successful acknowledgment may save the pending record together with the next phase.

While the flag is true, forcibly terminating the process can lose the in-memory completion. The native UI should retain the visible save error until retry succeeds. Tests block `state.json` with a directory (independent of filesystem permissions), verify both ordinary and administrative-IO completion failure paths, restore the original path, retry, then reopen to verify exactly one durable completed record. No persistent schema field was added for this flag.
