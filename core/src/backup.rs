use super::{publish_immutable, resolve_sessions, validate, NameEdit, Result, Session, Store};
use chrono::DateTime;
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    os::fd::AsRawFd,
    path::{Path, PathBuf},
};
use uuid::Uuid;

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub(super) struct FullBackup {
    pub kind: String,
    pub schema_version: u32,
    pub id: String,
    pub created_at: String,
    pub sessions: Vec<Session>,
    pub base_sessions: Vec<Session>,
    pub name_edits: Vec<NameEdit>,
}
#[derive(Clone, Serialize)]
pub(super) struct Entry {
    pub id: String,
    pub file_name: String,
    pub path: String,
    pub created_at: String,
    pub session_count: usize,
    pub name_edit_count: usize,
    pub byte_count: u64,
}
pub(super) struct Recognized {
    pub entry: Entry,
    bytes: Vec<u8>,
}
fn error(e: impl std::fmt::Display) -> String {
    format!("備份作業失敗：{e}")
}
fn namespace_is_safe(dir: &Path) -> Result<bool> {
    match fs::symlink_metadata(dir) {
        Ok(meta) if meta.file_type().is_symlink() || !meta.is_dir() => {
            Err("備份資料夾無法安全存取，原有檔案已保留".into())
        }
        Ok(_) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(error(e)),
    }
}
pub(super) fn lock(dir: &Path) -> Result<File> {
    if !namespace_is_safe(dir)? {
        fs::create_dir(dir).map_err(error)?;
    }
    let path = dir.join(".backup.lock");
    if fs::symlink_metadata(&path).is_ok_and(|m| m.file_type().is_symlink() || !m.is_file()) {
        return Err("備份資料夾無法安全存取，原有檔案已保留".into());
    }
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)
        .map_err(error)?;
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err("備份資料夾正在使用，請稍後重試".into());
    }
    Ok(file)
}
fn valid(b: &FullBackup) -> bool {
    if b.kind != "interlude-full-backup"
        || b.schema_version != 1
        || Uuid::parse_str(&b.id).is_err()
        || DateTime::parse_from_rfc3339(&b.created_at).is_err()
    {
        return false;
    }
    let store = Store {
        sessions: b.base_sessions.clone(),
        name_edits: b.name_edits.clone(),
        ..Store::default()
    };
    validate(&store).is_ok() && resolve_sessions(&b.base_sessions, &b.name_edits) == b.sessions
}
pub(super) fn inventory(dir: &Path) -> Result<Vec<Recognized>> {
    if !namespace_is_safe(dir)? {
        return Ok(vec![]);
    }
    let mut found = vec![];
    for entry in fs::read_dir(dir).map_err(error)? {
        let path = entry.map_err(error)?.path();
        let Some(id) = path.file_stem().and_then(|s| s.to_str()) else {
            continue;
        };
        if path.extension().and_then(|s| s.to_str()) != Some("json")
            || Uuid::parse_str(id)
                .ok()
                .is_none_or(|uuid| uuid.to_string() != id)
        {
            continue;
        }
        let meta = fs::symlink_metadata(&path).map_err(error)?;
        if !meta.is_file() || meta.file_type().is_symlink() {
            continue;
        }
        if meta.len() > 128 * 1024 * 1024 {
            return Err(error("備份檔案過大，原檔案已保留"));
        }
        let bytes = fs::read(&path).map_err(error)?;
        let Ok(backup) = serde_json::from_slice::<FullBackup>(&bytes) else {
            continue;
        };
        if backup.id != id || !valid(&backup) {
            continue;
        }
        found.push(Recognized {
            entry: Entry {
                id: backup.id,
                file_name: path.file_name().unwrap().to_string_lossy().into_owned(),
                path: path.to_string_lossy().into_owned(),
                created_at: backup.created_at,
                session_count: backup.base_sessions.len(),
                name_edit_count: backup.name_edits.len(),
                byte_count: bytes.len() as u64,
            },
            bytes,
        });
    }
    found.sort_by(|a, b| {
        DateTime::parse_from_rfc3339(&b.entry.created_at)
            .unwrap()
            .cmp(&DateTime::parse_from_rfc3339(&a.entry.created_at).unwrap())
            .then(b.entry.id.cmp(&a.entry.id))
    });
    Ok(found)
}
pub(super) fn cached(entries: &[Recognized]) -> Vec<Entry> {
    entries.iter().take(5).map(|e| e.entry.clone()).collect()
}
pub(super) fn write_complete(dir: &Path, backup: &FullBackup) -> Result<()> {
    if !valid(backup) {
        return Err("備份內容驗證失敗，未建立新備份".into());
    }
    publish_immutable(dir, &backup.id, backup).map_err(error)?;
    File::open(dir).and_then(|f| f.sync_all()).map_err(error)
}
pub(super) fn rotate(dir: &Path, entries: &[Recognized]) -> Result<()> {
    // Validate every deletion candidate before removing any; cloud conflicts or altered paths abort.
    for entry in entries.iter().skip(5) {
        let path = PathBuf::from(&entry.entry.path);
        let m = fs::symlink_metadata(&path).map_err(error)?;
        if !m.is_file()
            || m.file_type().is_symlink()
            || fs::read(&path).map_err(error)? != entry.bytes
        {
            return Err("備份檔案已變更，請重新整理後重試".into());
        }
    }
    for entry in entries.iter().skip(5) {
        fs::remove_file(&entry.entry.path).map_err(error)?;
    }
    File::open(dir).and_then(|f| f.sync_all()).map_err(error)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn failed_new_write_does_not_rotate_old_files() {
        let d = tempfile::tempdir().unwrap();
        let mut old = vec![];
        for i in 0..5 {
            let b = FullBackup {
                kind: "interlude-full-backup".into(),
                schema_version: 1,
                id: Uuid::new_v4().to_string(),
                created_at: format!("2026-11-11T00:00:0{i}Z"),
                sessions: vec![],
                base_sessions: vec![],
                name_edits: vec![],
            };
            write_complete(d.path(), &b).unwrap();
            old.push(d.path().join(format!("{}.json", b.id)));
        }
        let mut bad = FullBackup {
            kind: "interlude-full-backup".into(),
            schema_version: 2,
            id: Uuid::new_v4().to_string(),
            created_at: "2026-11-11T00:00:06Z".into(),
            sessions: vec![],
            base_sessions: vec![],
            name_edits: vec![],
        };
        assert!(write_complete(d.path(), &bad).is_err());
        for p in &old {
            assert!(p.exists())
        }
        // An actual no-replace write conflict is also rejected without changing any prior copy.
        bad.schema_version = 1;
        super::super::atomic_write(&d.path().join(format!("{}.json", bad.id)), b"user content")
            .unwrap();
        assert!(write_complete(d.path(), &bad).is_err());
        for p in &old {
            assert!(p.exists())
        }
    }
    #[test]
    fn changed_rotation_candidate_aborts_before_deleting_any_old_copy() {
        let dir = tempfile::tempdir().unwrap();
        for i in 0..7 {
            let backup = FullBackup {
                kind: "interlude-full-backup".into(),
                schema_version: 1,
                id: Uuid::new_v4().to_string(),
                created_at: format!("2026-11-11T00:00:0{i}Z"),
                sessions: vec![],
                base_sessions: vec![],
                name_edits: vec![],
            };
            write_complete(dir.path(), &backup).unwrap();
        }
        let entries = inventory(dir.path()).unwrap();
        std::fs::write(
            &entries.last().unwrap().entry.path,
            b"changed by another writer",
        )
        .unwrap();
        assert!(rotate(dir.path(), &entries).is_err());
        for entry in entries {
            assert!(std::path::Path::new(&entry.entry.path).exists());
        }
    }
}
