use interlude_core::Engine;
use serde_json::{json, Value};
fn start_break(e: &mut Engine, snapshot: &Value) -> Value {
    e.call(json!({"cmd":"start_break","expected_id":snapshot["timer"]["id"]}))
}
#[test]
fn direct_break_is_fixed_five_minutes_preserves_settings_and_completes_normally() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    let idle = e.call(json!({"cmd":"settings","break_minutes":12}));
    let rest = start_break(&mut e, &idle);
    assert!(rest.get("error").is_none(), "{rest}");
    assert_eq!(rest["timer"]["phase"], "break");
    assert_eq!(rest["timer"]["status"], "running");
    assert_eq!(rest["timer"]["target_seconds"], 300);
    assert_eq!(rest["settings"]["break_minutes"], 12);
    assert_eq!(rest["sessions"].as_array().unwrap().len(), 0);
    e.advance_for_test(300000);
    let finished = e.call(json!({"cmd":"tick"}));
    assert_eq!(finished["event"], "break_completed");
    assert_eq!(finished["sessions"].as_array().unwrap().len(), 0);
}
#[test]
fn interrupted_focus_is_durable_but_zero_second_focus_is_not_recorded() {
    for paused in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = Engine::open(dir.path()).unwrap();
        e.call(json!({"cmd":"start","task":"important focus"}));
        e.advance_for_test(42000);
        let current = e.call(json!({"cmd":if paused{"pause"}else{"snapshot"}}));
        let rest = start_break(&mut e, &current);
        assert_eq!(rest["timer"]["target_seconds"], 300);
        assert_eq!(rest["sessions"].as_array().unwrap().len(), 1);
        assert_eq!(rest["sessions"][0]["task"], "important focus");
        assert_eq!(rest["sessions"][0]["active_seconds"], 42);
        assert_eq!(rest["sessions"][0]["status"], "interrupted");
        drop(e);
        let mut e = Engine::open(dir.path()).unwrap();
        let reopened = e.call(json!({"cmd":"snapshot"}));
        assert_eq!(reopened["sessions"], rest["sessions"]);
        assert_eq!(reopened["timer"]["phase"], "break");
    }
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    let current = e.call(json!({"cmd":"start","task":"zero"}));
    let rest = start_break(&mut e, &current);
    assert_eq!(rest["sessions"].as_array().unwrap().len(), 0);
}
#[test]
fn repeated_or_stale_break_actions_never_reset_an_existing_break() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    let idle = e.call(json!({"cmd":"snapshot"}));
    let first = start_break(&mut e, &idle);
    e.advance_for_test(42000);
    let second = start_break(&mut e, &first);
    assert_eq!(second["timer"]["id"], first["timer"]["id"]);
    assert_eq!(second["timer"]["remaining_seconds"], 258);
    let paused = e.call(json!({"cmd":"pause"}));
    let still_paused = start_break(&mut e, &paused);
    assert_eq!(still_paused["timer"]["status"], "paused");
    assert_eq!(still_paused["timer"]["remaining_seconds"], 258);
    assert!(start_break(&mut e, &idle).get("error").is_some());
    assert!(e.call(json!({"cmd":"start_break"})).get("error").is_some());
}
#[test]
fn awaiting_focus_can_start_rest_without_duplicating_completed_record() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"auto_next":true}));
    e.call(json!({"cmd":"start","task":"finished"}));
    e.advance_for_test(60000);
    let done = e.call(json!({"cmd":"tick"}));
    let rest = start_break(&mut e, &done);
    assert_eq!(rest["sessions"], done["sessions"]);
    assert_eq!(rest["timer"]["phase"], "break");
    assert_eq!(rest["timer"]["target_seconds"], 300);
}
#[test]
fn failed_break_save_keeps_the_current_focus_and_can_retry_without_losing_it() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    e.call(json!({"cmd":"start","task":"must survive"}));
    e.advance_for_test(42000);
    let current = e.call(json!({"cmd":"pause"}));
    let state = dir.path().join("state.json");
    let old = dir.path().join("state.original.json");
    std::fs::rename(&state, &old).unwrap();
    std::fs::create_dir(&state).unwrap();
    let failed = start_break(&mut e, &current);
    assert!(failed.get("error").is_some());
    assert_eq!(failed["timer"], current["timer"]);
    assert_eq!(failed["sessions"], current["sessions"]);
    assert_eq!(failed["record_pending_save"], false);
    std::fs::remove_dir(&state).unwrap();
    std::fs::rename(old, &state).unwrap();
    let retried = start_break(&mut e, &failed);
    assert!(retried.get("error").is_none());
    assert_eq!(retried["sessions"].as_array().unwrap().len(), 1);
    assert_eq!(retried["sessions"][0]["active_seconds"], 42);
    drop(e);
    let mut e = Engine::open(dir.path()).unwrap();
    assert_eq!(
        e.call(json!({"cmd":"snapshot"}))["sessions"],
        retried["sessions"]
    );
}
#[test]
fn completion_at_direct_break_boundary_is_retained_pending_when_storage_fails() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1}));
    let focus = e.call(json!({"cmd":"start","task":"boundary"}));
    e.advance_for_test(60000);
    let state = dir.path().join("state.json");
    let old = dir.path().join("state.original.json");
    std::fs::rename(&state, &old).unwrap();
    std::fs::create_dir(&state).unwrap();
    let failed = start_break(&mut e, &focus);
    assert!(failed.get("error").is_some());
    assert_eq!(failed["event"], "focus_completed");
    assert_eq!(failed["record_pending_save"], true);
    assert_eq!(failed["timer"]["phase"], "focus");
    assert_eq!(failed["timer"]["status"], "awaiting_ack");
    assert_eq!(failed["sessions"].as_array().unwrap().len(), 1);
    assert_eq!(failed["sessions"][0]["status"], "completed");
    assert_eq!(failed["sessions"][0]["active_seconds"], 60);
    std::fs::remove_dir(&state).unwrap();
    std::fs::rename(old, &state).unwrap();
    let recovered = e.call(json!({"cmd":"tick"}));
    assert_eq!(recovered["record_pending_save"], false);
    let rest = start_break(&mut e, &recovered);
    assert_eq!(rest["timer"]["phase"], "break");
    assert_eq!(rest["timer"]["target_seconds"], 300);
    assert_eq!(rest["sessions"], failed["sessions"]);
}
#[test]
fn successful_direct_rest_at_completion_boundary_suppresses_old_timer_notification_event() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1}));
    let focus = e.call(json!({"cmd":"start","task":"boundary success"}));
    e.advance_for_test(60000);
    let rest = start_break(&mut e, &focus);
    assert!(rest.get("error").is_none());
    assert_eq!(rest["timer"]["phase"], "break");
    assert_eq!(rest["timer"]["status"], "running");
    assert_ne!(rest["timer"]["id"], focus["timer"]["id"]);
    assert!(
        rest.get("event").is_none(),
        "old completion event must not refer to new break id: {rest}"
    );
    assert_eq!(rest["sessions"].as_array().unwrap().len(), 1);
    assert_eq!(rest["sessions"][0]["status"], "completed");
    assert_eq!(rest["record_pending_save"], false);
}
#[test]
fn successful_direct_rest_at_break_boundary_suppresses_old_break_completion_event() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::open(dir.path()).unwrap();
    let idle = e.call(json!({"cmd":"snapshot"}));
    let first = start_break(&mut e, &idle);
    e.advance_for_test(300000);
    let next = start_break(&mut e, &first);
    assert!(next.get("error").is_none());
    assert_eq!(next["timer"]["target_seconds"], 300);
    assert_eq!(next["timer"]["status"], "running");
    assert_ne!(next["timer"]["id"], first["timer"]["id"]);
    assert!(next.get("event").is_none());
    assert_eq!(next["sessions"].as_array().unwrap().len(), 0);
}
