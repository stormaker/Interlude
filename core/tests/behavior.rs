use interlude_core::Engine;
use serde_json::json;
#[test]
fn paused_time_is_excluded_and_completion_is_once() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1}));
    e.call(json!({"cmd":"start","task":"write"}));
    e.advance_for_test(20_000);
    e.call(json!({"cmd":"pause"}));
    e.advance_for_test(90_000);
    assert_eq!(
        e.call(json!({"cmd":"snapshot"}))["timer"]["remaining_seconds"],
        40
    );
    e.call(json!({"cmd":"resume"}));
    e.advance_for_test(40_000);
    assert_eq!(e.call(json!({"cmd":"tick"}))["event"], "focus_completed");
    assert_eq!(
        e.call(json!({"cmd":"tick"}))["sessions"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        e.call(json!({"cmd":"start"}))["timer"]["status"],
        "awaiting_ack"
    );
}
#[test]
fn recover_paused_without_counting_downtime() {
    let d = tempfile::tempdir().unwrap();
    {
        let mut e = Engine::open(d.path()).unwrap();
        e.call(json!({"cmd":"start"}));
        e.advance_for_test(9000);
        e.call(json!({"cmd":"pause"}));
    }
    let mut e = Engine::open(d.path()).unwrap();
    let s = e.call(json!({"cmd":"snapshot"}));
    assert_eq!(s["timer"]["status"], "paused");
    assert_eq!(s["timer"]["remaining_seconds"], 1791);
}
#[test]
fn sync_is_idempotent_and_conflicts_are_preserved() {
    let a = tempfile::tempdir().unwrap();
    let b = tempfile::tempdir().unwrap();
    let shared = tempfile::tempdir().unwrap();
    let mut e = Engine::open(a.path()).unwrap();
    e.call(json!({"cmd":"start"}));
    e.advance_for_test(1000);
    e.call(json!({"cmd":"stop"}));
    let s = e.call(json!({"cmd":"sync","folder":shared.path()}));
    assert!(s.get("error").is_none(), "{s}");
    let mut f = Engine::open(b.path()).unwrap();
    f.call(json!({"cmd":"sync","folder":shared.path()}));
    let s = f.call(json!({"cmd":"sync"}));
    assert_eq!(s["sessions"].as_array().unwrap().len(), 1);
    let file = std::fs::read_dir(shared.path().join("Interlude-records"))
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    let mut record: serde_json::Value =
        serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
    record["task"] = json!("changed");
    std::fs::write(&file, serde_json::to_vec(&record).unwrap()).unwrap();
    assert!(e.call(json!({"cmd":"sync"})).get("error").is_some());
    assert_eq!(
        serde_json::from_slice::<serde_json::Value>(&std::fs::read(file).unwrap()).unwrap()["task"],
        "changed"
    );
}
#[test]
fn corrupt_store_is_never_replaced() {
    let d = tempfile::tempdir().unwrap();
    std::fs::write(d.path().join("state.json"), "broken").unwrap();
    assert!(Engine::open(d.path()).is_err());
    assert_eq!(
        std::fs::read_to_string(d.path().join("state.json")).unwrap(),
        "broken"
    );
}
#[test]
fn settings_validate_and_export_guard_formula() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    assert!(e
        .call(json!({"cmd":"settings","focus_minutes":0}))
        .get("error")
        .is_some());
    e.call(json!({"cmd":"start","task":"=1+1"}));
    e.advance_for_test(1000);
    e.call(json!({"cmd":"stop"}));
    let path = d.path().join("out.csv");
    e.call(json!({"cmd":"export","path":path,"format":"csv"}));
    assert!(std::fs::read_to_string(path).unwrap().contains("'=1+1"));
}
#[test]
fn settings_only_affect_next_round_and_suspend_pauses() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"start"}));
    e.advance_for_test(10000);
    let s = e.call(json!({"cmd":"settings","focus_minutes":1}));
    assert_eq!(s["timer"]["target_seconds"], 1800);
    assert_eq!(s["timer"]["remaining_seconds"], 1790);
    e.call(json!({"cmd":"suspend"}));
    e.advance_for_test(100000);
    assert_eq!(
        e.call(json!({"cmd":"tick"}))["timer"]["remaining_seconds"],
        1790
    );
    e.call(json!({"cmd":"stop"}));
    e.call(json!({"cmd":"start"}));
    assert_eq!(
        e.call(json!({"cmd":"snapshot"}))["timer"]["target_seconds"],
        60
    );
}
#[test]
fn fixed_seed_state_model_1000_actions_preserves_bounds_and_unique_ids() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    let mut seed = 0xabcdu64;
    for _ in 0..1200 {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        let cmd = ["start", "tick", "pause", "resume", "stop", "ack", "suspend"]
            [(seed >> 32) as usize % 7];
        e.advance_for_test((seed % 400) * 1000);
        let s = e.call(json!({"cmd":cmd,"task":"state model"}));
        assert!(s.get("error").is_none(), "{s}");
        let t = &s["timer"];
        assert!(t["active_seconds"].as_u64().unwrap() <= t["target_seconds"].as_u64().unwrap());
        let records = s["sessions"].as_array().unwrap();
        let mut ids = std::collections::BTreeSet::new();
        for r in records {
            assert!(ids.insert(r["id"].as_str().unwrap()));
            assert!(r["active_seconds"].as_u64().unwrap() <= r["target_seconds"].as_u64().unwrap());
        }
    }
}
#[test]
fn duplicate_ack_does_not_restart_or_add_records() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"auto_next":true}));
    e.call(json!({"cmd":"start"}));
    e.advance_for_test(60000);
    e.call(json!({"cmd":"tick"}));
    e.call(json!({"cmd":"ack"}));
    e.advance_for_test(3000);
    let s = e.call(json!({"cmd":"ack"}));
    assert_eq!(s["timer"]["remaining_seconds"], 57);
    assert_eq!(s["sessions"].as_array().unwrap().len(), 1);
}
#[test]
fn second_engine_cannot_open_same_store() {
    let d = tempfile::tempdir().unwrap();
    let e = Engine::open(d.path()).unwrap();
    assert!(Engine::open(d.path()).is_err());
    drop(e);
    assert!(Engine::open(d.path()).is_ok());
}
#[test]
fn stale_notification_cannot_ack_newer_round() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"auto_next":true}));
    e.call(json!({"cmd":"start"}));
    e.advance_for_test(60000);
    let first = e.call(json!({"cmd":"tick"}));
    let old = first["timer"]["id"].clone();
    e.call(json!({"cmd":"ack","expected_id":old}));
    e.advance_for_test(60000);
    e.call(json!({"cmd":"tick"}));
    let rejected = e.call(json!({"cmd":"ack","expected_id":old}));
    assert!(rejected.get("error").is_some());
    assert_eq!(rejected["timer"]["status"], "awaiting_ack");
}

#[test]
fn explicit_break_starts_rest_even_with_auto_next_and_is_idempotent() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"break_minutes":2,"auto_next":true}));
    e.call(json!({"cmd":"start","task":"focus"}));
    e.advance_for_test(60_000);
    let done = e.call(json!({"cmd":"tick"}));
    let id = done["timer"]["id"].clone();
    let r = e.call(json!({"cmd":"take_break","expected_id":id}));
    assert_eq!(r["timer"]["phase"], "break");
    assert_eq!(r["timer"]["status"], "running");
    assert_eq!(r["timer"]["remaining_seconds"], 120);
    let r2 = e.call(json!({"cmd":"take_break","expected_id":id}));
    assert_eq!(r2["timer"]["id"], r["timer"]["id"]);
    assert_eq!(r2["sessions"].as_array().unwrap().len(), 1);
    let reopened_dir = d.path().to_owned();
    drop(e);
    let mut e = Engine::open(&reopened_dir).unwrap();
    let r = e.call(json!({"cmd":"snapshot"}));
    assert_eq!(r["sessions"][0]["status"], "completed");
    assert_eq!(r["sessions"][0]["active_seconds"], 60);
}
