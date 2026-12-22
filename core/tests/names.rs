use interlude_core::{default_task_for_hour, Engine};
use serde_json::{json, Value};
fn record(e: &mut Engine, task: &str) -> Value {
    e.call(json!({"cmd":"start","task":task}));
    e.advance_for_test(1200);
    let r = e.call(json!({"cmd":"stop"}));
    r["sessions"].as_array().unwrap().last().unwrap().clone()
}
fn rename(e: &mut Engine, id: &Value, name: &str, old: &str) -> Value {
    e.call(json!({"cmd":"rename","id":id,"name":name,"expected_name":old}))
}
#[test]
fn rename_cas_is_durable_and_base_facts_stay_immutable() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    let original = record(&mut e, "未命名專注");
    let id = &original["id"];
    let r = rename(&mut e, id, "  新任務  ", "未命名專注");
    assert!(r.get("error").is_none(), "{r}");
    let mut expected = original.clone();
    expected["task"] = json!("新任務");
    assert_eq!(r["sessions"][0], expected);
    assert!(rename(&mut e, id, "覆蓋", "未命名專注")
        .get("error")
        .is_some());
    for invalid in ["".to_string(), "  ".to_string(), "字".repeat(81)] {
        assert!(rename(&mut e, id, &invalid, "新任務")
            .get("error")
            .is_some());
    }
    assert!(rename(
        &mut e,
        &json!(uuid::Uuid::new_v4().to_string()),
        "其他",
        "新任務"
    )
    .get("error")
    .is_some());
    let store: Value =
        serde_json::from_slice(&std::fs::read(d.path().join("state.json")).unwrap()).unwrap();
    assert_eq!(store["sessions"][0], original);
    assert_eq!(store["name_edits"].as_array().unwrap().len(), 1);
    drop(e);
    let mut e = Engine::open(d.path()).unwrap();
    assert_eq!(e.call(json!({"cmd":"snapshot"}))["sessions"][0], expected);
    let csv = d.path().join("records.csv");
    e.call(json!({"cmd":"export","format":"csv","path":csv}));
    assert!(std::fs::read_to_string(csv).unwrap().contains("新任務"));
    let backup = d.path().join("backup.json");
    e.call(json!({"cmd":"export","format":"json","path":backup}));
    let b: Value = serde_json::from_slice(&std::fs::read(backup).unwrap()).unwrap();
    assert_eq!(b["sessions"][0], expected);
    assert_eq!(b["base_sessions"][0], original);
    assert_eq!(b["name_edits"].as_array().unwrap().len(), 1);
}
#[test]
fn concurrent_renames_merge_deterministically_and_followup_revision_advances() {
    let a = tempfile::tempdir().unwrap();
    let b = tempfile::tempdir().unwrap();
    let shared = tempfile::tempdir().unwrap();
    let mut e = Engine::open(a.path()).unwrap();
    let r = record(&mut e, "base");
    let id = &r["id"];
    e.call(json!({"cmd":"sync","folder":shared.path()}));
    let mut f = Engine::open(b.path()).unwrap();
    f.call(json!({"cmd":"sync","folder":shared.path()}));
    rename(&mut e, id, "A", "base");
    rename(&mut f, id, "B", "base");
    assert!(e.call(json!({"cmd":"sync"})).get("error").is_none());
    assert!(f.call(json!({"cmd":"sync"})).get("error").is_none());
    let x = e.call(json!({"cmd":"sync"}));
    let y = f.call(json!({"cmd":"sync"}));
    assert_eq!(x["sessions"], y["sessions"]);
    let old = x["sessions"][0]["task"].as_str().unwrap();
    rename(&mut e, id, "final", old);
    e.call(json!({"cmd":"sync"}));
    let y = f.call(json!({"cmd":"sync"}));
    assert_eq!(y["sessions"][0]["task"], "final");
    let s: Value =
        serde_json::from_slice(&std::fs::read(b.path().join("state.json")).unwrap()).unwrap();
    assert_eq!(s["name_edits"].as_array().unwrap().len(), 3);
    assert_eq!(s["sessions"][0], r);
}
#[test]
fn edits_arriving_before_sessions_are_retained_and_bad_conflicts_preserved() {
    let d = tempfile::tempdir().unwrap();
    let shared = tempfile::tempdir().unwrap();
    let edit_dir = shared.path().join("Interlude-name-edits");
    std::fs::create_dir_all(&edit_dir).unwrap();
    let id = uuid::Uuid::new_v4().to_string();
    let op = uuid::Uuid::new_v4().to_string();
    let edit = json!({"op_id":op,"session_id":id,"task":"早到的名字","revision":1,"edited_at":"2026-11-11T00:00:00Z"});
    let file = edit_dir.join(format!("{op}.json"));
    std::fs::write(&file, serde_json::to_vec(&edit).unwrap()).unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    let first = e.call(json!({"cmd":"sync","folder":shared.path()}));
    assert!(first.get("error").is_none(), "{first}");
    assert!(first["sessions"].as_array().unwrap().is_empty());
    let records = shared.path().join("Interlude-records");
    let r = json!({"id":id,"task":"","started_at":"2026-11-11T00:00:00Z","ended_at":"2026-11-11T00:01:00Z","active_seconds":60,"target_seconds":1800,"status":"interrupted"});
    std::fs::write(
        records.join(format!("{id}.json")),
        serde_json::to_vec(&r).unwrap(),
    )
    .unwrap();
    let good = e.call(json!({"cmd":"sync"}));
    assert_eq!(good["sessions"][0]["task"], "早到的名字");
    let mut bad = edit.clone();
    bad["task"] = json!("衝突");
    std::fs::write(&file, serde_json::to_vec(&bad).unwrap()).unwrap();
    let rejected = e.call(json!({"cmd":"sync"}));
    assert!(rejected.get("error").is_some());
    assert_eq!(rejected["sessions"], good["sessions"]);
    assert_eq!(
        serde_json::from_slice::<Value>(&std::fs::read(file).unwrap()).unwrap(),
        bad
    );
}
#[test]
fn all_hours_cover_hourly_work_names_and_avoid_previous() {
    let mut names = std::collections::BTreeSet::new();
    for hour in 0..24 {
        let a = default_task_for_hour(hour, 0, None);
        let b = default_task_for_hour(hour, 1, None);
        assert_ne!(a, b);
        assert_eq!(default_task_for_hour(hour, 0, Some(&a)), b);
        names.insert(a);
        names.insert(b);
        names.insert(default_task_for_hour(hour, 2, None));
    }
    assert_eq!(names.len(), 38);
    assert_eq!(default_task_for_hour(6, 0, None), "曉露觀心");
    assert_eq!(default_task_for_hour(10, 0, None), "清風入念");
    assert_eq!(default_task_for_hour(14, 0, None), "雲間守靜");
    assert_eq!(default_task_for_hour(18, 0, None), "燈下澄心");
    assert_eq!(default_task_for_hour(22, 0, None), "月下止觀");
    assert_eq!(default_task_for_hour(2, 0, None), "星盡安住");
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    let s = e.call(json!({"cmd":"start","task":"  "}));
    assert!(names.contains(s["timer"]["task"].as_str().unwrap()));
}
#[test]
fn old_schema_without_name_edits_keeps_historical_blank_name() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    record(&mut e, "base");
    drop(e);
    let p = d.path().join("state.json");
    let mut old: Value = serde_json::from_slice(&std::fs::read(&p).unwrap()).unwrap();
    old.as_object_mut().unwrap().remove("name_edits");
    old["sessions"][0]["task"] = json!("");
    std::fs::write(&p, serde_json::to_vec(&old).unwrap()).unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    let s = e.call(json!({"cmd":"snapshot"}));
    assert_eq!(s["sessions"][0]["task"], "");
}
#[test]
fn generated_names_refresh_next_focus_but_explicit_names_survive() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"break_minutes":1,"auto_next":true}));
    let first = e.call(json!({"cmd":"start"}));
    assert_eq!(first["timer"]["auto_named"], true);
    let name = first["timer"]["task"].clone();
    e.advance_for_test(60000);
    e.call(json!({"cmd":"tick"}));
    let next = e.call(json!({"cmd":"ack"}));
    assert_ne!(next["timer"]["task"], name);
    e.call(json!({"cmd":"stop"}));
    e.call(json!({"cmd":"start","task":"my explicit task"}));
    e.advance_for_test(60000);
    e.call(json!({"cmd":"tick"}));
    let explicit = e.call(json!({"cmd":"ack"}));
    assert_eq!(explicit["timer"]["task"], "my explicit task");
    assert_eq!(explicit["timer"]["auto_named"], false);
}
#[test]
fn generated_name_refreshes_after_manual_break() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"break_minutes":1}));
    let first = e.call(json!({"cmd":"start"}));
    let name = first["timer"]["task"].clone();
    e.advance_for_test(60000);
    let done = e.call(json!({"cmd":"tick"}));
    e.call(json!({"cmd":"take_break","expected_id":done["timer"]["id"]}));
    e.advance_for_test(60000);
    e.call(json!({"cmd":"tick"}));
    let idle = e.call(json!({"cmd":"ack"}));
    let next = e.call(json!({"cmd":"start","task":idle["timer"]["task"]}));
    assert_eq!(next["timer"]["phase"], "focus");
    assert_ne!(next["timer"]["task"], name);
}
#[test]
fn malformed_name_ops_never_change_local_store_or_existing_remote_records() {
    let d = tempfile::tempdir().unwrap();
    let shared = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    let record = record(&mut e, "original");
    e.call(json!({"cmd":"sync","folder":shared.path()}));
    let before = std::fs::read(d.path().join("state.json")).unwrap();
    let op = uuid::Uuid::new_v4().to_string();
    let dir = shared.path().join("Interlude-name-edits");
    let file = dir.join(format!("{op}.json"));
    let valid = json!({"op_id":op,"session_id":record["id"],"task":"renamed","revision":1,"edited_at":"2026-11-11T00:00:00Z"});
    let mut cases = vec![];
    for (field, value) in [
        ("session_id", json!("invalid-reference")),
        ("op_id", json!(uuid::Uuid::new_v4().to_string())),
        ("revision", json!(0)),
        ("task", json!("字".repeat(81))),
        ("edited_at", json!("bad timestamp")),
    ] {
        let mut bad = valid.clone();
        bad[field] = value;
        cases.push(serde_json::to_vec(&bad).unwrap());
    }
    cases.push(b"{ broken json".to_vec());
    for bytes in cases {
        std::fs::write(&file, &bytes).unwrap();
        let r = e.call(json!({"cmd":"sync"}));
        assert!(r.get("error").is_some(), "{r}");
        assert_eq!(r["sessions"][0], record);
        assert_eq!(std::fs::read(d.path().join("state.json")).unwrap(), before);
        assert_eq!(std::fs::read(&file).unwrap(), bytes);
    }
}

#[test]
fn work_hours_have_three_distinct_names_each_including_seventeen() {
    let mut all = std::collections::BTreeSet::new();
    for hour in 8..=17 {
        let choices: Vec<_> = (0..3)
            .map(|n| default_task_for_hour(hour, n, None))
            .collect();
        assert_eq!(
            choices
                .iter()
                .collect::<std::collections::BTreeSet<_>>()
                .len(),
            3
        );
        for choice in 0..30 {
            let name = default_task_for_hour(hour, choice, None);
            let next = default_task_for_hour(hour, choice, Some(&name));
            assert_ne!(name, next);
            assert!(choices.contains(&next));
        }
        all.extend(choices);
    }
    assert_eq!(all.len(), 30);
    assert_eq!(default_task_for_hour(17, 0, None), "晚照收心");
    assert_eq!(default_task_for_hour(18, 0, None), "燈下澄心");
}

#[test]
fn legacy_empty_break_name_gets_default_on_next_focus() {
    let d = tempfile::tempdir().unwrap();
    {
        let mut e = Engine::open(d.path()).unwrap();
        e.call(json!({"cmd":"settings","auto_next":true}));
    }
    let path = d.path().join("state.json");
    let mut data: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    data["timer"]["phase"] = json!("break");
    data["timer"]["status"] = json!("awaiting_ack");
    data["timer"]["task"] = json!("");
    data["timer"].as_object_mut().unwrap().remove("auto_named");
    std::fs::write(&path, serde_json::to_vec(&data).unwrap()).unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    let next = e.call(json!({"cmd":"ack"}));
    assert_eq!(next["timer"]["phase"], "focus");
    assert_eq!(next["timer"]["auto_named"], true);
    assert!(!next["timer"]["task"].as_str().unwrap().is_empty());
    assert!(next["sessions"].as_array().unwrap().is_empty());
}
#[test]
fn next_task_draft_survives_break_ack_and_start_without_changing_history() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"break_minutes":1}));
    e.call(json!({"cmd":"start","task":"original focus"}));
    e.advance_for_test(60000);
    let done = e.call(json!({"cmd":"tick"}));
    e.call(json!({"cmd":"take_break","expected_id":done["timer"]["id"]}));
    e.advance_for_test(60000);
    let rested = e.call(json!({"cmd":"tick"}));
    let idle = e.call(
        json!({"cmd":"ack","expected_id":rested["timer"]["id"],"next_task":"next task draft"}),
    );
    assert_eq!(idle["timer"]["task"], "next task draft");
    assert_eq!(idle["timer"]["auto_named"], false);
    let started = e.call(json!({"cmd":"start","task":idle["timer"]["task"]}));
    assert_eq!(started["timer"]["task"], "next task draft");
    assert_eq!(started["sessions"][0]["task"], "original focus");
}
#[test]
fn empty_next_task_on_automatic_ack_gets_generated_name() {
    let d = tempfile::tempdir().unwrap();
    let mut e = Engine::open(d.path()).unwrap();
    e.call(json!({"cmd":"settings","focus_minutes":1,"auto_next":true}));
    e.call(json!({"cmd":"start","task":"old name"}));
    e.advance_for_test(60000);
    e.call(json!({"cmd":"tick"}));
    let next = e.call(json!({"cmd":"ack","next_task":"  "}));
    assert_eq!(next["timer"]["status"], "running");
    assert_eq!(next["timer"]["auto_named"], true);
    assert!(!next["timer"]["task"].as_str().unwrap().is_empty());
    assert_eq!(next["sessions"][0]["task"], "old name");
}
