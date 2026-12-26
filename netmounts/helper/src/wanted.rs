//! Which connections should be mounted right now, so a mount that drops can be told from
//! one the user unmounted. Kept in the runtime directory: it is about this login only.

use super::*;

/// How long a "still waiting" reason counts. Older means nobody is trying any more.
const FRESH: u64 = 180;

#[derive(Serialize, Deserialize, Clone, Default)]
pub struct Entry {
    /// Why the last reconnect is still waiting; empty when it was never needed.
    #[serde(default)]
    why: String,
    #[serde(default)]
    at: u64,
}

type Entries = HashMap<String, Entry>;

fn path() -> PathBuf {
    let var = |name| std::env::var(name).ok().filter(|d| !d.is_empty()).map(PathBuf::from);
    var("MOUNTSCTL_RUN_DIR")
        .or_else(|| var("XDG_RUNTIME_DIR").map(|d| d.join("netmounts")))
        .unwrap_or_else(|| log_path().with_file_name(""))
        .join("wanted.json")
}

fn now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

pub fn read() -> Entries {
    fs::read_to_string(path()).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
}

fn change(edit: impl FnOnce(&mut Entries)) {
    let p = path();
    if let Some(d) = p.parent() {
        let _ = private_dir(d);
    }
    let _lock = lock_file(&p.with_extension("lock"));
    let mut m = read();
    edit(&mut m);
    let _ = write_atomic(&p, &serde_json::to_string(&m).unwrap_or_default());
}

pub fn has(id: &str) -> bool {
    read().contains_key(id)
}

pub fn add(id: &str) {
    change(|m| { m.insert(id.into(), Entry::default()); });
}

/// Still wanted, but it can't work yet.
pub fn waiting(id: &str, why: &str) {
    change(|m| { m.insert(id.into(), Entry { why: why.into(), at: now() }); });
}

/// Like `waiting`, unless the user gave up on it in the meantime.
pub fn still_waiting(id: &str, why: &str) {
    change(|m| {
        if let Some(e) = m.get_mut(id) {
            *e = Entry { why: why.into(), at: now() };
        }
    });
}

pub fn drop_ids(ids: &[&str]) -> Vec<(String, Entry)> {
    let mut gone = Vec::new();
    change(|m| gone = ids.iter().filter_map(|id| m.remove_entry(*id)).collect());
    gone
}

pub fn restore(entries: Vec<(String, Entry)>) {
    change(|m| m.extend(entries));
}

impl Entry {
    pub fn reason(&self) -> &str {
        if now().saturating_sub(self.at) < FRESH { &self.why } else { "" }
    }
}
