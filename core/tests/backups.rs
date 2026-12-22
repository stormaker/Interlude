use interlude_core::Engine;
use serde_json::{json, Value};
fn record(e: &mut Engine, task: &str) -> Value {
    e.call(json!({"cmd":"start","task":task}));
    e.advance_for_test(3000);
    e.call(json!({"cmd":"stop"}))["sessions"][0].clone()
}
fn config(e: &mut Engine, folder: &std::path::Path) {
    let r = e.call(json!({"cmd":"sync","folder":folder}));
    assert!(r.get("error").is_none(), "{r}");
}
#[test]
fn six_full_backups_rotate_to_five_without_deleting_any_focus_history() {
    let local = tempfile::tempdir().unwrap();
    let cloud = tempfile::tempdir().unwrap();
    let mut e = Engine::open(local.path()).unwrap();
    let original = record(&mut e, "base");
    e.call(json!({"cmd":"rename","id":original["id"],"name":"effective","expected_name":"base"}));
    config(&mut e, cloud.path());
    for i in 0..6 {
        e.set_backup_time_for_test(1700000000 + i);
        let r = e.call(json!({"cmd":"backup","force":true}));
        assert!(r.get("error").is_none(), "{r}");
        assert_eq!(
            r["backups"].as_array().unwrap().len(),
            std::cmp::min(i as usize + 1, 5)
        );
        assert_eq!(r["sessions"][0]["task"], "effective");
    }
    let r = e.call(json!({"cmd":"backup_status"}));
    let files = r["backups"].as_array().unwrap();
    assert_eq!(files.len(), 5);
    for entry in files {
        let b: Value =
            serde_json::from_slice(&std::fs::read(entry["path"].as_str().unwrap()).unwrap())
                .unwrap();
        assert_eq!(b["kind"], "interlude-full-backup");
        assert_eq!(b["schema_version"], 1);
        assert_eq!(b["base_sessions"][0], original);
        assert_eq!(b["sessions"][0]["task"], "effective");
        assert_eq!(b["name_edits"].as_array().unwrap().len(), 1);
    }
    assert_eq!(
        std::fs::read_dir(cloud.path().join("Interlude-records"))
            .unwrap()
            .count(),
        1
    );
    assert_eq!(
        std::fs::read_dir(cloud.path().join("Interlude-name-edits"))
            .unwrap()
            .count(),
        1
    );
}
#[test]
fn due_schedule_survives_restart_and_does_not_require_new_data() {
    let local = tempfile::tempdir().unwrap();
    let cloud = tempfile::tempdir().unwrap();
    let mut e = Engine::open(local.path()).unwrap();
    config(&mut e, cloud.path());
    e.set_backup_time_for_test(1700000000);
    let first = e.call(json!({"cmd":"backup"}));
    assert_eq!(first["backups"].as_array().unwrap().len(), 1);
    drop(e);
    let mut e = Engine::open(local.path()).unwrap();
    e.set_backup_time_for_test(1700001799);
    let notdue = e.call(json!({"cmd":"backup"}));
    assert_eq!(notdue["backups"].as_array().unwrap().len(), 1);
    e.set_backup_time_for_test(1700001800);
    let due = e.call(json!({"cmd":"backup"}));
    assert_eq!(due["backups"].as_array().unwrap().len(), 2);
}
#[test]
fn inventory_is_read_only_and_unrecognized_files_are_never_rotated() {
    let local = tempfile::tempdir().unwrap();
    let cloud = tempfile::tempdir().unwrap();
    let mut e = Engine::open(local.path()).unwrap();
    config(&mut e, cloud.path());
    let namespace = cloud.path().join("Interlude-backups");
    let before = std::fs::read(local.path().join("state.json")).unwrap();
    let s = e.call(json!({"cmd":"backup_status"}));
    assert!(s.get("error").is_none());
    assert!(!namespace.exists());
    assert_eq!(
        std::fs::read(local.path().join("state.json")).unwrap(),
        before
    );
    std::fs::create_dir(&namespace).unwrap();
    let malformed = namespace.join(format!("{}.json", uuid::Uuid::new_v4()));
    let unrelated = namespace.join("my-notes.json");
    std::fs::write(&malformed, "bad json").unwrap();
    std::fs::write(&unrelated, "personal notes").unwrap();
    for i in 0..6 {
        e.set_backup_time_for_test(1700000000 + i);
        assert!(e
            .call(json!({"cmd":"backup","force":true}))
            .get("error")
            .is_none());
    }
    assert_eq!(std::fs::read_to_string(malformed).unwrap(), "bad json");
    assert_eq!(
        std::fs::read_to_string(unrelated).unwrap(),
        "personal notes"
    );
}
#[test]
fn corrupt_sync_records_or_unwritable_new_namespace_never_delete_old_backups() {
    let local = tempfile::tempdir().unwrap();
    let cloud = tempfile::tempdir().unwrap();
    let mut e = Engine::open(local.path()).unwrap();
    record(&mut e, "history");
    config(&mut e, cloud.path());
    e.set_backup_time_for_test(1700000000);
    let good = e.call(json!({"cmd":"backup","force":true}));
    let path = std::path::PathBuf::from(good["backups"][0]["path"].as_str().unwrap());
    let bytes = std::fs::read(&path).unwrap();
    let bad = cloud
        .path()
        .join("Interlude-records")
        .join(format!("{}.json", uuid::Uuid::new_v4()));
    std::fs::write(&bad, "bad record").unwrap();
    let fail = e.call(json!({"cmd":"backup","force":true}));
    assert!(fail.get("error").is_some());
    assert_eq!(std::fs::read(&path).unwrap(), bytes);
    assert_eq!(fail["sessions"].as_array().unwrap().len(), 1);
    std::fs::remove_file(bad).unwrap();
    let ns = cloud.path().join("Interlude-backups");
    let moved = cloud.path().join("preserved-backups");
    std::fs::rename(&ns, &moved).unwrap();
    std::fs::write(&ns, "user file blocks backup folder").unwrap();
    assert!(e
        .call(json!({"cmd":"backup","force":true}))
        .get("error")
        .is_some());
    assert_eq!(
        std::fs::read(moved.join(path.file_name().unwrap())).unwrap(),
        bytes
    );
    assert_eq!(
        std::fs::read_to_string(ns).unwrap(),
        "user file blocks backup folder"
    );
}
#[test]
fn long_administrative_io_counts_once_and_never_causes_false_pause_or_duplicate_completion() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1}));
    e.call(json!({"cmd":"start","task":"focused"}));
    let work = e.account_administrative_io_for_test(12000);
    assert_eq!(work["timer"]["status"], "running");
    assert_eq!(work["timer"]["active_seconds"], 12);
    assert_eq!(e.call(json!({"cmd":"tick"}))["timer"]["status"], "running");
    let complete = e.account_administrative_io_for_test(50000);
    assert_eq!(complete["event"], "focus_completed");
    assert_eq!(complete["timer"]["active_seconds"], 60);
    let repeated = e.account_administrative_io_for_test(50000);
    assert_eq!(repeated["sessions"].as_array().unwrap().len(), 1);
    assert!(repeated.get("event").is_none());
}
#[test]
fn completion_save_failure_stays_pending_and_retries_until_one_record_is_durable() {
    let dir = tempfile::tempdir().unwrap();
    let mut engine = Engine::open(dir.path()).unwrap();
    engine.call(json!({"cmd":"settings","focus_minutes":1}));
    engine.call(json!({"cmd":"start","task":"durability"}));
    let state = dir.path().join("state.json");
    let preserved = dir.path().join("state.preserved.json");
    std::fs::rename(&state, &preserved).unwrap();
    std::fs::create_dir(&state).unwrap();
    let failed = engine.administrative_io_command_for_test(json!({"cmd":"backup_status"}), 60000);
    assert_eq!(failed["event"], "focus_completed");
    assert_eq!(failed["record_pending_save"], true);
    assert!(failed.get("error").is_some());
    assert_eq!(failed["sessions"].as_array().unwrap().len(), 1);
    let retried = engine.call(json!({"cmd":"tick"}));
    assert_eq!(retried["record_pending_save"], true);
    assert!(retried.get("event").is_none());
    assert!(retried.get("error").is_some());
    assert_eq!(retried["sessions"], failed["sessions"]);
    std::fs::remove_dir(&state).unwrap();
    std::fs::rename(preserved, &state).unwrap();
    let saved = engine.call(json!({"cmd":"tick"}));
    assert_eq!(saved["record_pending_save"], false);
    assert!(saved.get("error").is_none());
    assert!(saved.get("event").is_none());
    assert_eq!(saved["sessions"], failed["sessions"]);
    drop(engine);
    let mut reopened = Engine::open(dir.path()).unwrap();
    let durable = reopened.call(json!({"cmd":"snapshot"}));
    assert_eq!(durable["record_pending_save"], false);
    assert_eq!(durable["sessions"], failed["sessions"]);
    assert_eq!(durable["timer"]["status"], "awaiting_ack");
}
#[test]
fn ordinary_completion_failure_keeps_one_pending_record_and_emits_event_once() {
    let dir = tempfile::tempdir().unwrap();
    let mut engine = Engine::open(dir.path()).unwrap();
    engine.call(json!({"cmd":"settings","focus_minutes":1}));
    engine.call(json!({"cmd":"start","task":"regular completion"}));
    let state = dir.path().join("state.json");
    let original = dir.path().join("state.original.json");
    std::fs::rename(&state, &original).unwrap();
    std::fs::create_dir(&state).unwrap();
    engine.advance_for_test(60000);
    let first = engine.call(json!({"cmd":"tick"}));
    assert_eq!(first["event"], "focus_completed");
    assert_eq!(first["record_pending_save"], true);
    assert_eq!(first["timer"]["status"], "awaiting_ack");
    assert_eq!(first["sessions"].as_array().unwrap().len(), 1);
    let again = engine.call(json!({"cmd":"tick"}));
    assert!(again.get("event").is_none());
    assert_eq!(again["record_pending_save"], true);
    assert_eq!(again["sessions"], first["sessions"]);
    std::fs::remove_dir(&state).unwrap();
    std::fs::rename(original, &state).unwrap();
    let recovered = engine.call(json!({"cmd":"tick"}));
    assert_eq!(recovered["record_pending_save"], false);
    assert_eq!(recovered["sessions"], first["sessions"]);
    drop(engine);
    let mut reopened = Engine::open(dir.path()).unwrap();
    assert_eq!(
        reopened.call(json!({"cmd":"snapshot"}))["sessions"],
        first["sessions"]
    );
}

#[test]
fn reopening_existing_backups_does_not_report_never_backed_up() {
    let d = tempfile::tempdir().unwrap();
    let cloud = tempfile::tempdir().unwrap();
    {
        let mut engine = Engine::open(d.path()).unwrap();
        engine.call(json!({"cmd":"sync","folder":cloud.path()}));
        let saved = engine.call(json!({"cmd":"backup","force":true}));
        assert!(saved.get("error").is_none(), "{saved}");
    }
    let mut engine = Engine::open(d.path()).unwrap();
    let snapshot = engine.call(json!({"cmd":"snapshot"}));
    assert_eq!(snapshot["backups"].as_array().unwrap().len(), 1);
    assert_eq!(snapshot["backup_status"], "備份已儲存到同步資料夾");
}
