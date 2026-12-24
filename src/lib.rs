use serde::{Deserialize, Serialize};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

pub const MAX_ENTRY: usize = 24 * 1024 * 1024;
pub const MAX_HISTORY: usize = 72 * 1024 * 1024;
const MAX_ITEMS: usize = 180;
const MAX_PINNED: usize = 30;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub enum Kind {
    Text,
    Html,
    Rtf,
    Files,
    Png,
    DibV5,
    Dib,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct Format {
    pub kind: Kind,
    pub bytes: Vec<u8>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct Payload(pub Vec<Format>);

impl Payload {
    pub fn format(&self, kind: Kind) -> Option<&[u8]> {
        self.0
            .iter()
            .find(|f| f.kind == kind)
            .map(|f| f.bytes.as_slice())
    }

    pub fn size(&self) -> usize {
        self.0.iter().map(|f| f.bytes.len()).sum()
    }

    pub fn category(&self) -> Kind {
        for kind in [Kind::Files, Kind::Png, Kind::DibV5, Kind::Dib] {
            if self.format(kind).is_some() {
                return kind;
            }
        }
        Kind::Text
    }

    pub fn label(&self) -> String {
        match self.category() {
            Kind::Files => {
                let paths = self.files();
                let first = paths.first().map_or("Файлы", |s| {
                    let name = s.trim_end_matches(['\\', '/']);
                    if name.is_empty() {
                        s.as_str()
                    } else {
                        name.rsplit(['\\', '/']).next().unwrap_or(name)
                    }
                });
                if paths.len() <= 1 {
                    first.into()
                } else {
                    format!("{first} и ещё {}", paths.len() - 1)
                }
            }
            Kind::Png | Kind::Dib | Kind::DibV5 => "Изображение".into(),
            _ => self.format(Kind::Text).map_or_else(
                || "Форматированный текст".into(),
                |bytes| {
                    decode_wide(bytes)
                        .split('\0')
                        .next()
                        .unwrap_or_default()
                        .into()
                },
            ),
        }
    }

    /// Return (multiple items, explicit directory) without probing disk or network paths.
    /// CF_HDROP doesn't include attributes. A path without a final separator is ambiguous.
    pub fn file_flags(&self) -> (bool, bool) {
        let Some(data) = self.format(Kind::Files).filter(|data| data.len() >= 20) else {
            return (false, false);
        };
        let start = u32::from_le_bytes(data[..4].try_into().unwrap()) as usize;
        let Some(body) = data.get(start..) else {
            return (false, false);
        };
        let width = if data[16..20] == [0; 4] { 1 } else { 2 };
        let mut units = body.chunks_exact(width);
        let mut last = 0;
        for chunk in &mut units {
            let code = if width == 2 {
                u16::from_le_bytes([chunk[0], chunk[1]])
            } else {
                u16::from(chunk[0])
            };
            if code == 0 {
                break;
            }
            last = code;
        }
        let many = last != 0
            && units
                .next()
                .is_some_and(|chunk| chunk.iter().any(|b| *b != 0));
        (many, !many && matches!(last, 47 | 92))
    }

    pub fn files(&self) -> Vec<String> {
        let Some(data) = self.format(Kind::Files) else {
            return Vec::new();
        };
        if data.len() < 20 {
            return Vec::new();
        }
        let start = u32::from_le_bytes(data[..4].try_into().unwrap()) as usize;
        let Some(body) = data.get(start..) else {
            return Vec::new();
        };
        let list = if data[16..20] == [0, 0, 0, 0] {
            String::from_utf8_lossy(body).into_owned()
        } else {
            decode_wide(body)
        };
        list.split('\0')
            .take_while(|part| !part.is_empty())
            .map(str::to_owned)
            .collect()
    }
}

fn decode_wide(bytes: &[u8]) -> String {
    String::from_utf16_lossy(
        &bytes
            .chunks_exact(2)
            .map(|b| u16::from_le_bytes([b[0], b[1]]))
            .collect::<Vec<_>>(),
    )
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Entry {
    pub id: u64,
    pub pinned: bool,
    pub timestamp: u64,
    pub payload: Arc<Payload>,
    pub label: String,
    // Keep a searchable copy of file names and paths, since the preview is abbreviated.
    search: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct History {
    pub entries: Vec<Entry>,
    next_id: u64,
}

// Disk persistence tracks immutable payloads by history ID. Ordering, pinning,
// timestamps and next-ID are the small mutable index; a removed/undone entry
// without a committed payload is included again in the delta.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryVersion {
    next_id: u64,
    entries: Vec<EntryStamp>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct EntryStamp {
    id: u64,
    pinned: bool,
    timestamp: u64,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct HistoryDelta {
    version: HistoryVersion,
    new_entries: Vec<Entry>,
}

impl History {
    pub fn version(&self) -> HistoryVersion {
        HistoryVersion {
            next_id: self.next_id,
            entries: self
                .entries
                .iter()
                .map(|e| EntryStamp {
                    id: e.id,
                    pinned: e.pinned,
                    timestamp: e.timestamp,
                })
                .collect(),
        }
    }

    pub fn delta_from(&self, previous: &HistoryVersion) -> Option<HistoryDelta> {
        let version = self.version();
        if version == *previous {
            return None;
        }
        let known: std::collections::HashSet<_> = previous.entries.iter().map(|e| e.id).collect();
        let new_entries = self
            .entries
            .iter()
            .filter(|e| !known.contains(&e.id))
            .cloned()
            .collect();
        Some(HistoryDelta {
            version,
            new_entries,
        })
    }

    /// Replay one authenticated, complete generation transactionally. A corrupt
    /// or inconsistent journal never replaces a partially reconstructed history.
    pub fn apply_delta(&mut self, delta: HistoryDelta) -> bool {
        use std::collections::{HashMap, HashSet};
        let HistoryDelta {
            version,
            new_entries,
        } = delta;
        if version.next_id < self.next_id || version.entries.len() > MAX_ITEMS {
            return false;
        }
        let old: HashMap<_, _> = self.entries.iter().map(|e| (e.id, e)).collect();
        let mut added = HashMap::new();
        for entry in new_entries {
            if old.contains_key(&entry.id) || added.insert(entry.id, entry).is_some() {
                return false;
            }
        }
        let mut seen = HashSet::new();
        let mut entries = Vec::with_capacity(version.entries.len());
        let (mut bytes, mut pinned_count, mut pinned_bytes) = (0usize, 0usize, 0usize);
        for stamp in version.entries {
            if stamp.id == 0 || stamp.id > version.next_id || !seen.insert(stamp.id) {
                return false;
            }
            let Some(mut item) = added
                .remove(&stamp.id)
                .or_else(|| old.get(&stamp.id).map(|e| (*e).clone()))
            else {
                return false;
            };
            item.pinned = stamp.pinned;
            item.timestamp = stamp.timestamp;
            let size = item.payload.size();
            if size > MAX_ENTRY {
                return false;
            }
            bytes = bytes.saturating_add(size);
            if item.pinned {
                pinned_count += 1;
                pinned_bytes = pinned_bytes.saturating_add(size);
            }
            if bytes > MAX_HISTORY
                || pinned_count > MAX_PINNED
                || pinned_bytes > MAX_HISTORY - MAX_ENTRY
            {
                return false;
            }
            entries.push(item);
        }
        if !added.is_empty() {
            return false;
        }
        self.entries = entries;
        self.next_id = version.next_id;
        true
    }
}

impl History {
    pub fn record(&mut self, payload: Payload) -> u64 {
        let timestamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        let entry = if let Some(index) = self.entries.iter().position(|e| *e.payload == payload) {
            let mut entry = self.entries.remove(index);
            entry.timestamp = timestamp;
            entry
        } else {
            self.next_id += 1;
            let label = payload.label();
            let mut search = label.to_lowercase();
            if payload.category() == Kind::Files {
                for path in payload.files() {
                    search.push('\n');
                    search.push_str(&path.to_lowercase());
                }
            }
            Entry {
                id: self.next_id,
                pinned: false,
                timestamp,
                payload: Arc::new(payload),
                label,
                search,
            }
        };
        let id = entry.id;
        self.entries.insert(0, entry);
        self.trim();
        id
    }

    fn trim(&mut self) {
        let mut bytes = self
            .entries
            .iter()
            .filter(|e| e.pinned)
            .map(|e| e.payload.size())
            .sum::<usize>();
        let mut count = self.entries.iter().filter(|e| e.pinned).count();
        self.entries.retain(|entry| {
            if entry.pinned {
                return true;
            }
            let size = entry.payload.size();
            if count >= MAX_ITEMS || bytes + size > MAX_HISTORY {
                return false;
            }
            count += 1;
            bytes += size;
            true
        });
    }

    pub fn toggle_pin(&mut self, id: u64) -> bool {
        let pinned = self.entries.iter().filter(|e| e.pinned).count();
        let bytes = self
            .entries
            .iter()
            .filter(|e| e.pinned)
            .map(|e| e.payload.size())
            .sum::<usize>();
        let Some(entry) = self.entries.iter_mut().find(|e| e.id == id) else {
            return false;
        };
        if !entry.pinned
            && (pinned >= MAX_PINNED || bytes + entry.payload.size() > MAX_HISTORY - MAX_ENTRY)
        {
            return false;
        }
        entry.pinned = !entry.pinned;
        true
    }

    pub fn remove(&mut self, id: u64) {
        self.entries.retain(|e| e.id != id);
    }

    pub fn clear_unpinned(&mut self) {
        self.entries.retain(|e| e.pinned);
    }

    pub fn matches<'a>(&'a self, query: &str) -> impl Iterator<Item = &'a Entry> {
        let query = query.trim().to_lowercase();
        self.entries
            .iter()
            .filter(move |entry| entry.search.contains(&query))
    }
}
