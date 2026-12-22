mod backup;
use chrono::{DateTime, Local, Timelike, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    ffi::{CStr, CString},
    fs::{self, OpenOptions},
    io::Write,
    os::{fd::AsRawFd, raw::c_char},
    path::{Path, PathBuf},
    sync::{Mutex, OnceLock},
    time::Instant,
};
use uuid::Uuid;
type Result<T> = std::result::Result<T, String>;
#[derive(Clone, Serialize, Deserialize)]
pub struct Settings {
    pub focus_minutes: u64,
    pub break_minutes: u64,
    pub theme: String,
    pub auto_next: bool,
    pub sync_folder: Option<String>,
}
impl Default for Settings {
    fn default() -> Self {
        Self {
            focus_minutes: 30,
            break_minutes: 5,
            theme: "moss".into(),
            auto_next: false,
            sync_folder: None,
        }
    }
}
#[derive(Clone, Serialize, Deserialize, PartialEq, Debug)]
pub struct Session {
    pub id: String,
    pub task: String,
    pub started_at: String,
    pub ended_at: String,
    pub active_seconds: u64,
    pub target_seconds: u64,
    pub status: String,
}
#[derive(Clone, Serialize, Deserialize, PartialEq, Debug)]
pub struct NameEdit {
    pub op_id: String,
    pub session_id: String,
    pub task: String,
    pub revision: u64,
    pub edited_at: String,
}

/// Work hours 08–17 each select three original titles; other hours retain six-time pairs.
/// UUID entropy selects a title, avoiding the immediately preceding matching title.
pub fn default_task_for_hour(hour: u32, choice: usize, previous: Option<&str>) -> String {
    let names: &[&str] = match hour % 24 {
        8 => &["晨窗入靜", "一息觀心", "清光初定"],
        9 => &["竹影凝神", "案前守一", "晨露澄心"],
        10 => &["清風入念", "晴窗照心", "雲舒意定"],
        11 => &["午前止觀", "心歸當下", "靜水涵光"],
        12 => &["午間小憩", "清茶緩息", "半日安然"],
        13 => &["午後歸心", "竹下聽息", "靜坐澄懷"],
        14 => &["雲間守靜", "一念清明", "松風定意"],
        15 => &["申時舒懷", "茶煙息念", "放下片刻"],
        16 => &["斜陽觀照", "心隨雲緩", "清風解倦"],
        17 => &["晚照收心", "暮色安住", "一日歸寧"],
        6..=7 => &["曉露觀心", "晨光入定"],
        18..=21 => &["燈下澄心", "初夜聽息"],
        22..=23 | 0..=1 => &["月下止觀", "夜靜松心"],
        _ => &["星盡安住", "將曉空明"],
    };
    let index = choice % names.len();
    names[if previous == Some(names[index]) {
        (index + 1) % names.len()
    } else {
        index
    }]
    .into()
}
fn valid_name_edit(e: &NameEdit) -> bool {
    Uuid::parse_str(&e.op_id).is_ok()
        && Uuid::parse_str(&e.session_id).is_ok()
        && !e.task.trim().is_empty()
        && e.task == e.task.trim()
        && e.task.chars().count() <= 80
        && e.revision > 0
        && DateTime::parse_from_rfc3339(&e.edited_at).is_ok()
}
#[derive(Clone, Serialize, Deserialize)]
struct Timer {
    phase: String,
    status: String,
    task: String,
    id: String,
    started_at: String,
    target_seconds: u64,
    active_ms: u64,
    #[serde(default)]
    auto_named: bool,
}
impl Default for Timer {
    fn default() -> Self {
        Self {
            phase: "focus".into(),
            status: "idle".into(),
            task: String::new(),
            id: String::new(),
            started_at: String::new(),
            target_seconds: 1800,
            active_ms: 0,
            auto_named: false,
        }
    }
}
#[derive(Clone, Serialize, Deserialize)]
struct Store {
    version: u32,
    settings: Settings,
    timer: Timer,
    sessions: Vec<Session>,
    #[serde(default)]
    name_edits: Vec<NameEdit>,
    #[serde(default)]
    last_backup_at: Option<String>,
    #[serde(default)]
    last_backup_id: Option<String>,
    #[serde(default)]
    last_backup_folder: Option<String>,
}
impl Default for Store {
    fn default() -> Self {
        Self {
            version: 1,
            settings: Settings::default(),
            timer: Timer::default(),
            sessions: vec![],
            name_edits: vec![],
            last_backup_at: None,
            last_backup_id: None,
            last_backup_folder: None,
        }
    }
}
pub struct Engine {
    data: Store,
    dir: PathBuf,
    last: Instant,
    last_save: Instant,
    sync_status: String,
    _lock: std::fs::File,
    backups: Vec<backup::Entry>,
    backup_status: String,
    backup_committed: bool,
    backup_time: Option<DateTime<Utc>>,
    record_pending_save: bool,
}
fn now() -> String {
    Utc::now().to_rfc3339()
}
fn valid_session(s: &Session) -> bool {
    Uuid::parse_str(&s.id).is_ok()
        && s.task.len() <= 4096
        && s.target_seconds > 0
        && s.target_seconds <= 10800
        && s.active_seconds <= s.target_seconds
        && ["completed", "interrupted"].contains(&s.status.as_str())
        && DateTime::parse_from_rfc3339(&s.started_at).is_ok()
        && DateTime::parse_from_rfc3339(&s.ended_at).is_ok()
}
fn validate(s: &Store) -> Result<()> {
    if s.version != 1 {
        return Err("不支援的紀錄版本".into());
    }
    validate_settings(&s.settings)?;
    if s.last_backup_at
        .as_ref()
        .is_some_and(|date| DateTime::parse_from_rfc3339(date).is_err())
        || s.last_backup_id
            .as_ref()
            .is_some_and(|id| Uuid::parse_str(id).is_err())
    {
        return Err("備份紀錄無效，原檔案已保留".into());
    }
    if !["focus", "break"].contains(&s.timer.phase.as_str())
        || !["idle", "running", "paused", "awaiting_ack"].contains(&s.timer.status.as_str())
        || s.timer.target_seconds == 0
        || s.timer.target_seconds > 10800
        || s.timer.active_ms > s.timer.target_seconds * 1000
    {
        return Err("計時紀錄無效".into());
    }
    let mut ids = BTreeMap::new();
    for r in &s.sessions {
        if !valid_session(r) || ids.insert(&r.id, r).is_some() {
            return Err("專注紀錄無效或重複".into());
        }
    }
    let mut edits = BTreeMap::new();
    for edit in &s.name_edits {
        // The referenced base session may arrive in a later sync operation.
        if !valid_name_edit(edit) || edits.insert(&edit.op_id, edit).is_some() {
            return Err("名稱修改紀錄無效或重複，原始檔案已保留".into());
        }
    }
    Ok(())
}
fn validate_settings(s: &Settings) -> Result<()> {
    if !(1..=180).contains(&s.focus_minutes)
        || !(1..=60).contains(&s.break_minutes)
        || !["moss", "ocean", "apricot", "rose", "lavender", "night"].contains(&s.theme.as_str())
    {
        return Err("時長或皮膚無效：專注 1–180 分鐘，休息 1–60 分鐘".into());
    }
    Ok(())
}
fn atomic_write(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = path.parent().ok_or("路徑無效")?;
    fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    let tmp = parent.join(format!(".interlude-{}.tmp", Uuid::new_v4()));
    let result = (|| {
        let mut f = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&tmp)
            .map_err(|e| e.to_string())?;
        f.write_all(bytes)
            .and_then(|_| f.sync_all())
            .map_err(|e| e.to_string())?;
        fs::rename(&tmp, path).map_err(|e| e.to_string())
    })();
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}
fn merge_directory<T: Clone + PartialEq + serde::de::DeserializeOwned>(
    dir: &Path,
    local: &[T],
    key: impl Fn(&T) -> &String,
    valid: impl Fn(&T) -> bool,
) -> Result<BTreeMap<String, T>> {
    fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let mut records: BTreeMap<String, T> =
        local.iter().map(|s| (key(s).clone(), s.clone())).collect();
    for entry in fs::read_dir(dir).map_err(|e| e.to_string())? {
        let p = entry.map_err(|e| e.to_string())?.path();
        if p.extension().and_then(|s| s.to_str()) != Some("json") {
            continue;
        }
        if fs::metadata(&p).map_err(|e| e.to_string())?.len() > 65536 {
            return Err(format!("同步檔案過大：{}", p.display()));
        }
        let bytes = fs::read(&p).map_err(|e| e.to_string())?;
        if bytes.len() > 65536 {
            return Err(format!("同步檔案過大：{}", p.display()));
        }
        let record: T = serde_json::from_slice(&bytes)
            .map_err(|e| format!("同步檔案無效：{} ({e})", p.display()))?;
        if !valid(&record) || p.file_stem().and_then(|s| s.to_str()) != Some(key(&record)) {
            return Err(format!("同步紀錄無效：{}", p.display()));
        }
        if let Some(existing) = records.get(key(&record)) {
            if existing != &record {
                return Err(format!("紀錄衝突，雙方已保留，請檢查 {}", key(&record)));
            }
        } else {
            records.insert(key(&record).clone(), record);
        }
    }
    Ok(records)
}
fn publish_immutable<T: Serialize + serde::de::DeserializeOwned + PartialEq>(
    dir: &Path,
    id: &str,
    record: &T,
) -> Result<()> {
    let path = dir.join(format!("{id}.json"));
    let bytes = serde_json::to_vec_pretty(record).map_err(|e| e.to_string())?;
    let tmp = dir.join(format!(".{}.tmp", Uuid::new_v4()));
    atomic_write(&tmp, &bytes)?;
    let result = fs::hard_link(&tmp, &path);
    let _ = fs::remove_file(&tmp);
    match result {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
            let existing: T = serde_json::from_slice(&fs::read(&path).map_err(|e| e.to_string())?)
                .map_err(|e| e.to_string())?;
            if existing == *record {
                Ok(())
            } else {
                Err(format!("同步衝突，雙方已保留：{id}"))
            }
        }
        Err(e) => Err(format!("同步目錄不支援安全釋出：{e}")),
    }
}
fn resolve_sessions(base_sessions: &[Session], name_edits: &[NameEdit]) -> Vec<Session> {
    let mut winning: BTreeMap<&str, &NameEdit> = BTreeMap::new();
    for edit in name_edits {
        if winning
            .get(edit.session_id.as_str())
            .is_none_or(|current| (edit.revision, &edit.op_id) > (current.revision, &current.op_id))
        {
            winning.insert(&edit.session_id, edit);
        }
    }
    base_sessions
        .iter()
        .map(|base| {
            let mut result = base.clone();
            if let Some(edit) = winning.get(base.id.as_str()) {
                result.task = edit.task.clone();
            }
            result
        })
        .collect()
}

impl Engine {
    pub fn open(dir: &Path) -> Result<Self> {
        fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(dir.join("state.lock"))
            .map_err(|e| e.to_string())?;
        // flock is process-scoped and released when the owning file closes, including after a crash.
        if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
            return Err("紀錄正在由另一個 Interlude 程序使用，請關閉另一個例項後重試".into());
        }
        let path = dir.join("state.json");
        let mut data: Store = match fs::read(&path) {
            Ok(b) => serde_json::from_slice(&b)
                .map_err(|e| format!("紀錄檔案損壞，原檔案已保留：{} ({e})", path.display()))?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Store::default(),
            Err(e) => return Err(e.to_string()),
        };
        validate(&data)?;
        if data.timer.status == "running" {
            data.timer.status = "paused".into()
        }
        let mut engine = Self {
            data,
            dir: dir.to_owned(),
            last: Instant::now(),
            last_save: Instant::now(),
            sync_status: "僅本機".into(),
            _lock: lock,
            backups: vec![],
            backup_status: "尚未備份".into(),
            backup_committed: false,
            backup_time: None,
            record_pending_save: false,
        };
        engine.save()?;
        if engine.refresh_backups().is_err() {
            engine.backup_status = "備份失敗，請重試".into();
        }
        Ok(engine)
    }
    fn save(&mut self) -> Result<()> {
        validate(&self.data)?;
        atomic_write(
            &self.dir.join("state.json"),
            &serde_json::to_vec_pretty(&self.data).map_err(|e| e.to_string())?,
        )?;
        self.record_pending_save = false;
        Ok(())
    }
    fn advance(&mut self, ms: u64) {
        if self.data.timer.status == "running" {
            self.data.timer.active_ms = (self.data.timer.active_ms.saturating_add(ms))
                .min(self.data.timer.target_seconds * 1000)
        }
    }
    /// Deterministic clock for integration/state-model tests; native ABI never accepts time overrides.
    pub fn advance_for_test(&mut self, ms: u64) {
        self.advance(ms);
        self.last = Instant::now()
    }
    fn generated_task(&self) -> String {
        let previous = self
            .effective_sessions()
            .into_iter()
            .max_by(|a, b| a.started_at.cmp(&b.started_at).then(a.id.cmp(&b.id)))
            .map(|s| s.task);
        default_task_for_hour(
            Local::now().hour(),
            Uuid::new_v4().as_bytes()[0] as usize,
            previous.as_deref(),
        )
    }
    fn start(&mut self, phase: &str, task: String, auto_named: bool) {
        let needs_name = phase == "focus" && task.trim().is_empty();
        let auto_named = auto_named || needs_name;
        let task = if needs_name {
            self.generated_task()
        } else {
            task
        };
        let secs = if phase == "focus" {
            self.data.settings.focus_minutes * 60
        } else {
            self.data.settings.break_minutes * 60
        };
        self.data.timer = Timer {
            phase: phase.into(),
            status: "running".into(),
            task,
            id: Uuid::new_v4().to_string(),
            started_at: now(),
            target_seconds: secs,
            active_ms: 0,
            auto_named,
        };
        self.last = Instant::now()
    }
    fn record(&mut self, status: &str) {
        let t = &self.data.timer;
        if t.phase == "focus"
            && !t.id.is_empty()
            && !self.data.sessions.iter().any(|s| s.id == t.id)
        {
            self.data.sessions.push(Session {
                id: t.id.clone(),
                task: t.task.clone(),
                started_at: t.started_at.clone(),
                ended_at: now(),
                active_seconds: (t.active_ms / 1000).min(t.target_seconds),
                target_seconds: t.target_seconds,
                status: status.into(),
            });
            if status == "completed" {
                self.record_pending_save = true;
            }
        }
    }
    fn effective_sessions(&self) -> Vec<Session> {
        resolve_sessions(&self.data.sessions, &self.data.name_edits)
    }
    /// Deterministic backup wall clock for tests; requests cannot override the production clock.
    pub fn set_backup_time_for_test(&mut self, epoch_seconds: i64) {
        self.backup_time = DateTime::<Utc>::from_timestamp(epoch_seconds, 0);
    }
    fn refresh_backups(&mut self) -> Result<()> {
        let Some(folder) = &self.data.settings.sync_folder else {
            self.backups.clear();
            self.backup_status = "尚未備份".into();
            return Ok(());
        };
        let entries = backup::inventory(&Path::new(folder).join("Interlude-backups"))?;
        self.backups = backup::cached(&entries);
        if self.backup_status == "尚未備份" && !self.backups.is_empty() {
            self.backup_status = "備份已儲存到同步資料夾".into();
        }
        Ok(())
    }
    fn backup(&mut self, force: bool) -> Result<()> {
        let folder = self
            .data
            .settings
            .sync_folder
            .clone()
            .ok_or("請先選擇同步資料夾")?;
        self.refresh_backups()?;
        let time = self.backup_time.unwrap_or_else(Utc::now);
        if !force
            && self.data.last_backup_folder.as_deref() == Some(&folder)
            && self
                .data
                .last_backup_at
                .as_ref()
                .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                .is_some_and(|last| time.signed_duration_since(last).num_seconds() < 1800)
        {
            self.backup_status = "距離上次備份尚未滿 30 分鐘".into();
            return Ok(());
        }
        self.sync()?;
        let dir = Path::new(&folder).join("Interlude-backups");
        let _lock = backup::lock(&dir)?;
        // Read all recognizable copies before writing; unreadable files prevent unsafe retention.
        backup::inventory(&dir)?;
        let full = backup::FullBackup {
            kind: "interlude-full-backup".into(),
            schema_version: 1,
            id: Uuid::new_v4().to_string(),
            created_at: time.to_rfc3339(),
            sessions: self.effective_sessions(),
            base_sessions: self.data.sessions.clone(),
            name_edits: self.data.name_edits.clone(),
        };
        backup::write_complete(&dir, &full)?;
        self.data.last_backup_folder = Some(folder);
        self.data.last_backup_at = Some(full.created_at);
        self.data.last_backup_id = Some(full.id);
        self.save()?;
        self.backup_committed = true;
        self.backup_status = "備份已儲存到同步資料夾".into();
        let entries = backup::inventory(&dir).map_err(|error| {
            self.backup_status = "備份已儲存，但舊備份清理失敗".into();
            format!("{}：{error}", self.backup_status)
        })?;
        self.backups = backup::cached(&entries);
        if let Err(error) = backup::rotate(&dir, &entries) {
            self.backup_status = "備份已儲存，但舊備份清理失敗".into();
            return Err(format!("{}：{error}", self.backup_status));
        }
        Ok(())
    }
    fn snapshot(&self, event: Option<String>, error: Option<String>) -> Value {
        let t = &self.data.timer;
        let mut v = json!({"settings":self.data.settings,"timer":{"id":t.id,"auto_named":t.auto_named,"phase":t.phase,"status":t.status,"task":t.task,"remaining_seconds":t.target_seconds.saturating_sub(t.active_ms/1000),"active_seconds":t.active_ms/1000,"target_seconds":t.target_seconds},"sessions":self.effective_sessions(),"sync_status":self.sync_status,"backups":self.backups,"backup_status":self.backup_status,"last_backup_at":self.data.last_backup_at,"last_backup_id":self.data.last_backup_id,"record_pending_save":self.record_pending_save});
        if let Some(e) = event {
            v["event"] = json!(e)
        }
        if let Some(e) = error {
            v["error"] = json!(e)
        }
        v
    }
    fn complete_transition(&mut self) -> Option<String> {
        if self.data.timer.status == "running"
            && self.data.timer.active_ms >= self.data.timer.target_seconds * 1000
        {
            self.record("completed");
            self.data.timer.status = "awaiting_ack".into();
            return Some(
                if self.data.timer.phase == "focus" {
                    "focus_completed"
                } else {
                    "break_completed"
                }
                .into(),
            );
        }
        None
    }
    fn account_administrative_io(&mut self, milliseconds: u64) -> Option<String> {
        self.advance(milliseconds);
        self.last = Instant::now();
        self.complete_transition()
    }
    /// Deterministic test clock for the same production IO accounting path. Native cannot inject durations.
    pub fn account_administrative_io_for_test(&mut self, milliseconds: u64) -> Value {
        let event = self.account_administrative_io(milliseconds);
        self.snapshot(event, None)
    }
    /// Runs the production administrative command path with a deterministic IO duration.
    /// Native requests cannot inject this timing override.
    pub fn administrative_io_command_for_test(
        &mut self,
        request: Value,
        milliseconds: u64,
    ) -> Value {
        self.backup_committed = false;
        let before = self.data.clone();
        let cmd = request["cmd"].as_str().unwrap_or("backup_status");
        self.administrative_call(cmd, &request, before, None, Some(milliseconds))
    }
    fn rollback_administration(&mut self, before: Store) {
        let timer = self.data.timer.clone();
        let completed = self
            .data
            .sessions
            .iter()
            .find(|s| s.id == timer.id)
            .cloned();
        self.data = before;
        self.data.timer = timer;
        if let Some(record) = completed {
            if !self.data.sessions.iter().any(|s| s.id == record.id) {
                self.data.sessions.push(record)
            }
        }
    }
    fn administrative_call(
        &mut self,
        cmd: &str,
        request: &Value,
        before: Store,
        mut event: Option<String>,
        io_duration_override: Option<u64>,
    ) -> Value {
        let op_started = Instant::now();
        let mut result = self.dispatch(cmd, request);
        if result.is_err() && !self.backup_committed {
            self.rollback_administration(before.clone());
        }
        let io_event = self.account_administrative_io(
            io_duration_override
                .unwrap_or_else(|| op_started.elapsed().as_millis().min(u64::MAX as u128) as u64),
        );
        event = event.or(io_event);
        if result.is_ok() && (cmd != "backup_status" || event.is_some()) {
            let save_started = Instant::now();
            result = self.save();
            let final_event = self.account_administrative_io(
                save_started.elapsed().as_millis().min(u64::MAX as u128) as u64,
            );
            if final_event.is_some() {
                event = event.or(final_event);
                // Timer is now awaiting confirmation, so saving cannot add further active time.
                if result.is_ok() {
                    result = self.save();
                    self.last = Instant::now();
                }
            }
            if result.is_ok() {
                self.last_save = Instant::now();
            }
        }
        if let Err(error) = result {
            if !self.backup_committed {
                self.rollback_administration(before);
            }
            if event.is_some() {
                if let Err(save_error) = self.save() {
                    return self.snapshot(event, Some(format!("{error}; {save_error}")));
                }
                self.last = Instant::now();
            }
            if cmd == "backup" && !self.backup_committed {
                self.backup_status = "備份失敗，請重試".into();
            }
            if cmd == "sync" {
                self.sync_status = "同步失敗，請重試".into();
            }
            return self.snapshot(event, Some(error));
        }
        self.snapshot(event, None)
    }
    pub fn call(&mut self, request: Value) -> Value {
        self.backup_committed = false;
        let before = self.data.clone();
        let pending_before = self.record_pending_save;
        let previous_last = self.last;
        let elapsed = self.last.elapsed().as_millis().min(u64::MAX as u128) as u64;
        self.last = Instant::now();
        self.advance(elapsed);
        let cmd = request["cmd"].as_str().unwrap_or("snapshot");
        let mut event = None;
        // Native suspend is delivered on sleep. A delayed callback > 5 seconds is conservatively paused,
        // rather than silently counting sleep or process suspension as productive work.
        if elapsed > 5000 && before.timer.status == "running" {
            self.data.timer.active_ms = before.timer.active_ms;
            self.data.timer.status = "paused".into();
        }
        event = event.or_else(|| self.complete_transition());
        if matches!(cmd, "sync" | "backup" | "backup_status") {
            return self.administrative_call(cmd, &request, before, event, None);
        }
        let after_progress = self.data.clone();
        let pending_after_progress = self.record_pending_save;
        let result = self.dispatch(cmd, &request).and_then(|_| {
            if event.is_some()
                || self.record_pending_save
                || (cmd != "snapshot"
                    && cmd != "backup_status"
                    && (cmd != "tick" || self.last_save.elapsed().as_secs() >= 15))
            {
                self.save()?;
                self.last_save = Instant::now()
            }
            Ok(())
        });
        if let Err(e) = result {
            if !self.backup_committed {
                if pending_after_progress {
                    self.data = after_progress;
                    self.record_pending_save = true;
                    self.last = Instant::now();
                } else {
                    self.data = before;
                    self.record_pending_save = pending_before;
                    self.last = previous_last;
                }
            }
            if cmd == "backup" && !self.backup_committed {
                self.backup_status = "備份失敗，請重試".into();
            }
            if cmd == "sync" {
                self.sync_status = "同步失敗，請重試".into()
            }
            return self.snapshot(
                if self.record_pending_save {
                    event
                } else {
                    None
                },
                Some(e),
            );
        }
        // A direct rest replaces the completed timer in this same command. Its old
        // completion event must not be associated with the newly returned break ID.
        let event = if cmd == "start_break"
            && self.data.timer.phase == "break"
            && self.data.timer.status == "running"
        {
            None
        } else {
            event
        };
        self.snapshot(event, None)
    }
    fn dispatch(&mut self, cmd: &str, r: &Value) -> Result<()> {
        match cmd {
            "snapshot" | "tick" => {}
            "backup_status" => self.refresh_backups()?,
            "backup" => {
                let force = match r.get("force") {
                    None => false,
                    Some(value) => value.as_bool().ok_or("備份強制選項無效")?,
                };
                self.backup(force)?;
            }
            "settings" => {
                let mut s = self.data.settings.clone();
                if let Some(n) = r.get("focus_minutes") {
                    s.focus_minutes = n.as_u64().ok_or("專注時長應為整數")?
                }
                if let Some(n) = r.get("break_minutes") {
                    s.break_minutes = n.as_u64().ok_or("休息時長應為整數")?
                }
                if let Some(n) = r.get("theme") {
                    s.theme = n.as_str().ok_or("皮膚無效")?.into()
                }
                if let Some(n) = r.get("auto_next") {
                    s.auto_next = n.as_bool().ok_or("迴圈設定無效")?
                }
                validate_settings(&s)?;
                self.data.settings = s;
                if self.data.timer.status == "idle" {
                    self.data.timer.target_seconds = if self.data.timer.phase == "focus" {
                        self.data.settings.focus_minutes * 60
                    } else {
                        self.data.settings.break_minutes * 60
                    };
                    self.data.timer.active_ms = 0
                }
            }
            "start" => {
                if self.data.timer.status == "idle" {
                    let task = r["task"].as_str().unwrap_or("").trim();
                    if task.len() > 4096 {
                        return Err("任務名過長".into());
                    }
                    let phase = self.data.timer.phase.clone();
                    let auto_named = task.is_empty()
                        || (self.data.timer.auto_named && task == self.data.timer.task);
                    let task = if (auto_named && phase == "focus") || task.is_empty() {
                        self.generated_task()
                    } else {
                        task.into()
                    };
                    self.start(&phase, task, auto_named)
                }
            }
            "pause" | "suspend" => {
                if self.data.timer.status == "running" {
                    self.data.timer.status = "paused".into()
                }
            }
            "resume" => {
                if self.data.timer.status == "paused" {
                    self.data.timer.status = "running".into();
                    self.last = Instant::now()
                }
            }
            "stop" => {
                if ["running", "paused"].contains(&self.data.timer.status.as_str()) {
                    self.record("interrupted");
                    self.data.timer = Timer {
                        target_seconds: self.data.settings.focus_minutes * 60,
                        ..Timer::default()
                    }
                }
            }
            "start_break" => {
                if r["expected_id"].as_str() != Some(&self.data.timer.id) {
                    return Err("這條休息提醒已過期，請開啟當前計時確認".into());
                }
                // A repeated direct-rest action must never restart or lengthen an active rest.
                if self.data.timer.phase == "break"
                    && ["running", "paused"].contains(&self.data.timer.status.as_str())
                {
                    return Ok(());
                }
                if self.data.timer.phase == "focus"
                    && ["running", "paused"].contains(&self.data.timer.status.as_str())
                    && self.data.timer.active_ms >= 1000
                {
                    self.record("interrupted");
                }
                let task = self.data.timer.task.clone();
                let auto_named = self.data.timer.auto_named;
                self.start("break", task, auto_named);
                // Direct rest is always five minutes; the configured next-round break is untouched.
                self.data.timer.target_seconds = 300;
            }
            "take_break" => {
                if r["expected_id"].as_str() != Some(&self.data.timer.id) {
                    return Err("這條休息提醒已過期，請開啟當前計時確認".into());
                }
                if self.data.timer.status != "awaiting_ack" || self.data.timer.phase != "focus" {
                    return Err("當前沒有待確認的專注完成紀錄".into());
                }
                let task = self.data.timer.task.clone();
                self.start("break", task, self.data.timer.auto_named);
            }
            "ack" => {
                if let Some(expected) = r.get("expected_id") {
                    if expected.as_str() != Some(&self.data.timer.id) {
                        return Err("這條提醒已過期，請開啟當前計時確認".into());
                    }
                }
                if self.data.timer.status == "awaiting_ack" {
                    let mut task = self.data.timer.task.clone();
                    let mut auto_named = self.data.timer.auto_named;
                    if let Some(next_task) = r.get("next_task") {
                        let draft = next_task.as_str().ok_or("任務名稱無效")?.trim();
                        if draft.len() > 4096 {
                            return Err("任務名過長".into());
                        }
                        auto_named = draft.is_empty() || (auto_named && draft == task);
                        task = draft.into();
                    }
                    if self.data.settings.auto_next {
                        let task = if auto_named {
                            self.generated_task()
                        } else {
                            task
                        };
                        self.start("focus", task, auto_named)
                    } else {
                        let phase = if self.data.timer.phase == "focus" {
                            "break"
                        } else {
                            "focus"
                        };
                        self.data.timer = Timer {
                            phase: phase.into(),
                            task,
                            auto_named,
                            target_seconds: if phase == "focus" {
                                self.data.settings.focus_minutes * 60
                            } else {
                                self.data.settings.break_minutes * 60
                            },
                            ..Timer::default()
                        }
                    }
                }
            }
            "rename" => {
                let id = r["id"].as_str().ok_or("請選擇要修改的專注紀錄")?;
                let name = r["name"].as_str().ok_or("請輸入專注名稱")?.trim();
                if name.is_empty() || name.chars().count() > 80 {
                    return Err("專注名稱不能為空，最多 80 個字元".into());
                }
                let current = self
                    .effective_sessions()
                    .into_iter()
                    .find(|s| s.id == id)
                    .ok_or("這條專注紀錄不存在，請重新整理後重試")?;
                if r["expected_name"].as_str() != Some(&current.task) {
                    return Err("名稱已發生變化，請重新整理後再修改".into());
                }
                if current.task != name {
                    let revision = self
                        .data
                        .name_edits
                        .iter()
                        .filter(|e| e.session_id == id)
                        .map(|e| e.revision)
                        .max()
                        .unwrap_or(0)
                        .checked_add(1)
                        .ok_or("名稱修改版本已達上限")?;
                    self.data.name_edits.push(NameEdit {
                        op_id: Uuid::new_v4().to_string(),
                        session_id: id.into(),
                        task: name.into(),
                        revision,
                        edited_at: now(),
                    });
                }
            }
            "export" => {
                let path = r["path"].as_str().ok_or("請選擇匯出路徑")?;
                let bytes = match r["format"].as_str() {
                    Some("json") => serde_json::to_vec_pretty(
                        &json!({"version":1,"sessions":self.effective_sessions(),"base_sessions":self.data.sessions,"name_edits":self.data.name_edits}),
                    )
                    .map_err(|e| e.to_string())?,
                    Some("csv") => self.csv().into_bytes(),
                    _ => return Err("匯出格式應為 csv 或 json".into()),
                };
                atomic_write(Path::new(path), &bytes)?
            }
            "sync" => {
                if let Some(folder) = r.get("folder") {
                    if folder.is_null() || folder.as_str() == Some("") {
                        self.data.settings.sync_folder = None;
                        self.sync_status = "僅本機".into();
                        return Ok(());
                    }
                    self.data.settings.sync_folder =
                        Some(folder.as_str().ok_or("同步目錄無效")?.into())
                }
                self.sync()?
            }
            _ => return Err(format!("未知操作：{cmd}")),
        }
        Ok(())
    }
    fn csv(&self) -> String {
        fn cell(s: &str) -> String {
            let trimmed = s.trim_start_matches(|c: char| c.is_whitespace());
            let guard =
                trimmed.starts_with(['=', '+', '-', '@']) || s.starts_with(['\t', '\r', '\n']);
            format!(
                "\"{}{}\"",
                if guard { "'" } else { "" },
                s.replace('"', "\"\"")
            )
        }
        let mut out =
            "\u{feff}id,task,started_at,ended_at,active_seconds,target_seconds,status\r\n"
                .to_string();
        for s in &self.effective_sessions() {
            out += &[
                &s.id,
                &s.task,
                &s.started_at,
                &s.ended_at,
                &s.active_seconds.to_string(),
                &s.target_seconds.to_string(),
                &s.status,
            ]
            .iter()
            .map(|s| cell(s))
            .collect::<Vec<_>>()
            .join(",");
            out += "\r\n"
        }
        out
    }
    fn sync(&mut self) -> Result<()> {
        let Some(folder) = &self.data.settings.sync_folder else {
            self.sync_status = "僅本機".into();
            return Ok(());
        };
        let root = Path::new(folder);
        if !root.is_dir() {
            return Err("同步目錄不可用，請重新選擇".into());
        }
        let record_dir = root.join("Interlude-records");
        let edit_dir = root.join("Interlude-name-edits");
        let records = merge_directory(
            &record_dir,
            &self.data.sessions,
            |s: &Session| &s.id,
            valid_session,
        )?;
        let edits = merge_directory(
            &edit_dir,
            &self.data.name_edits,
            |e: &NameEdit| &e.op_id,
            valid_name_edit,
        )?;
        // Validate both streams before publishing either. Unresolved edit refs are retained
        // because cloud folders can deliver operation files before their base sessions.
        for record in records.values() {
            publish_immutable(&record_dir, &record.id, record)?;
        }
        for edit in edits.values() {
            publish_immutable(&edit_dir, &edit.op_id, edit)?;
        }
        self.data.sessions = records.into_values().collect();
        self.data
            .sessions
            .sort_by(|a, b| a.started_at.cmp(&b.started_at).then(a.id.cmp(&b.id)));
        self.data.name_edits = edits.into_values().collect();
        self.sync_status = "已合併到同步資料夾".into();
        Ok(())
    }
}
static ENGINE: OnceLock<Mutex<std::result::Result<Engine, String>>> = OnceLock::new();
fn default_dir() -> PathBuf {
    std::env::var_os("INTERLUDE_DATA_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
                .join("Library/Application Support/Interlude")
        })
}
/// JSON request -> owned UTF-8 JSON response. Caller must release via interlude_free.
/// # Safety
/// `request` must be null or point to a valid NUL-terminated string for the call duration.
#[no_mangle]
pub unsafe extern "C" fn interlude_call(request: *const c_char) -> *mut c_char {
    let response = std::panic::catch_unwind(|| {
        let input = if request.is_null() {
            Err("請求為空".to_string())
        } else {
            CStr::from_ptr(request)
                .to_str()
                .map_err(|e| e.to_string())
                .and_then(|s| serde_json::from_str::<Value>(s).map_err(|e| e.to_string()))
        };
        let store = ENGINE.get_or_init(|| Mutex::new(Engine::open(&default_dir())));
        match store.lock() {
            Ok(mut guard) => match guard.as_mut() {
                Ok(engine) => match input {
                    Ok(r) => engine.call(r),
                    Err(e) => engine.snapshot(None, Some(e)),
                },
                Err(e) => json!({"error":e}),
            },
            Err(_) => json!({"error":"紀錄引擎狀態異常，請重新啟動"}),
        }
    })
    .unwrap_or_else(|_| json!({"error":"操作失敗，請重新啟動"}));
    CString::new(response.to_string()).unwrap().into_raw()
}
/// # Safety
/// `pointer` must be null or an unreleased pointer returned by interlude_call.
#[no_mangle]
pub unsafe extern "C" fn interlude_free(pointer: *mut c_char) {
    if !pointer.is_null() {
        drop(CString::from_raw(pointer))
    }
}
