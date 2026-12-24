use super::wide_path;
use bincode::Options;
use rust_clipboard::{History, HistoryDelta, HistoryVersion, MAX_ENTRY, MAX_HISTORY};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs::{File, OpenOptions, create_dir_all, metadata, read};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::ptr::{null, null_mut};
use std::slice;
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use windows_sys::Win32::Foundation::LocalFree;
use windows_sys::Win32::Security::Cryptography::{
    CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptProtectData, CryptUnprotectData,
};
use windows_sys::Win32::Storage::FileSystem::{
    MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH, MoveFileExW,
};

// A legacy checkpoint stays readable by older Clip versions. A new version
// commits authenticated deltas alongside it and checkpoints on clean shutdown.
const HEADER: &[u8] = b"BUFFER01";
const JOURNAL: &[u8] = b"BUFFERJ1";
const LIMIT: u64 = (MAX_HISTORY * 3) as u64;
const FRAME_LIMIT: u64 = LIMIT + 4096;
const COMPACT_AT: u64 = MAX_HISTORY as u64;
const JOURNAL_LIMIT: u64 = LIMIT + (MAX_ENTRY * 3) as u64 + 8192;
const CHECKPOINT_RESERVE: u64 = 4096;
type Hash = [u8; 32];
const ZERO: Hash = [0; 32];

pub fn directory() -> PathBuf {
    if let Some(dir) = std::env::var_os("BUFFER_TEST_DIR") {
        return PathBuf::from(dir);
    }
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("Buffer")
}

pub fn load_position() -> Option<(i32, i32)> {
    let path = directory().join("window-position");
    if metadata(&path).ok()?.len() > 80 {
        return None;
    }
    let text = std::fs::read_to_string(path).ok()?;
    let (x, y) = text.trim().split_once(' ')?;
    Some((x.parse().ok()?, y.parse().ok()?))
}

pub fn save_position(x: i32, y: i32) -> io::Result<()> {
    let directory = directory();
    create_dir_all(&directory)?;
    std::fs::write(directory.join("window-position"), format!("{x} {y}"))
}

fn invalid(reason: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, reason)
}
fn hash(bytes: &[u8]) -> Hash {
    Sha256::digest(bytes).into()
}
fn serde_options() -> impl Options {
    bincode::DefaultOptions::new()
        .with_limit(LIMIT)
        .reject_trailing_bytes()
}

fn load_legacy(path: &Path) -> io::Result<(History, Hash)> {
    let len = match metadata(path) {
        Ok(info) => info.len(),
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok((History::default(), ZERO)),
        Err(err) => return Err(err),
    };
    if len > FRAME_LIMIT {
        return Err(invalid("invalid history size"));
    }
    let mut file = Vec::with_capacity(len as usize);
    File::open(path)?
        .take(FRAME_LIMIT + 1)
        .read_to_end(&mut file)?;
    if file.len() as u64 != len {
        return Err(invalid("legacy history changed while reading"));
    }
    let digest = hash(&file);
    let plaintext = protected(
        file.strip_prefix(HEADER)
            .ok_or_else(|| invalid("invalid history format"))?,
        false,
    )?;
    // DPAPI owns a single guarded allocation, not an additional Vec copy.
    drop(file);
    let history = serde_options()
        .deserialize(plaintext.bytes())
        .map_err(io::Error::other)?;
    Ok((history, digest))
}

fn prepare_checkpoint(path: &Path, history: &History) -> io::Result<(tempfile::TempPath, Hash)> {
    let bytes = serde_options()
        .serialize(history)
        .map_err(io::Error::other)?;
    let encrypted = protected(&bytes, true)?;
    drop(bytes);
    let parent = path.parent().ok_or_else(|| invalid("missing parent"))?;
    create_dir_all(parent)?;
    let mut temp = tempfile::Builder::new()
        .prefix(".clip-history-")
        .tempfile_in(parent)?;
    temp.write_all(HEADER)?;
    temp.write_all(encrypted.bytes())?;
    temp.as_file().sync_all()?;
    let mut digest = Sha256::new();
    digest.update(HEADER);
    digest.update(encrypted.bytes());
    Ok((temp.into_temp_path(), digest.finalize().into()))
}

fn move_checkpoint(temp: &Path, path: &Path) -> io::Result<()> {
    if unsafe {
        MoveFileExW(
            wide_path(temp).as_ptr(),
            wide_path(path).as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    } == 0
    {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

#[derive(Debug, Serialize, Deserialize)]
struct Frame {
    base: Hash,
    before: Hash,
    seq: u64,
    change: Change,
}
#[derive(Debug, Serialize, Deserialize)]
enum Change {
    Delta(HistoryDelta),
    Checkpoint { target: Hash },
}

pub struct JournalStore {
    base_path: PathBuf,
    journal_path: PathBuf,
    base: Hash,
    previous: Hash,
    seq: u64,
    valid_len: u64,
    observed_len: u64,
    committed: HistoryVersion,
    checkpoint_on_disk: bool,
    poisoned: bool,
    prefix_hash: Sha256,
}

/// Valid prefix recovery is limited to a truncated *tail*. A complete invalid
/// frame, bad chain, missing payload or an unrelated changed base is corruption;
/// keep both files untouched rather than silently reverting or overwriting them.
pub fn open(path: &Path) -> io::Result<(History, JournalStore)> {
    let (mut history, actual_base) = load_legacy(path)?;
    let journal_path = path.with_extension("wal");
    let mut state = JournalStore {
        base_path: path.to_owned(),
        journal_path,
        base: actual_base,
        previous: ZERO,
        seq: 0,
        valid_len: 0,
        observed_len: 0,
        committed: history.version(),
        checkpoint_on_disk: false,
        poisoned: false,
        prefix_hash: Sha256::new(),
    };
    let mut file = match File::open(&state.journal_path) {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok((history, state)),
        Err(e) => return Err(e),
    };
    state.observed_len = file.metadata()?.len();
    if state.observed_len > JOURNAL_LIMIT {
        return Err(invalid("journal exceeds bounded size"));
    }
    let mut header = [0; 8];
    let prefix = state.observed_len.min(JOURNAL.len() as u64) as usize;
    file.read_exact(&mut header[..prefix])?;
    if header[..prefix] != JOURNAL[..prefix] {
        return Err(invalid("unknown journal header"));
    }
    if prefix < JOURNAL.len() {
        return Ok((history, state));
    }
    state.valid_len = JOURNAL.len() as u64;
    state.prefix_hash.update(JOURNAL);
    let mut anchor = None;
    let mut last_checkpoint = None;
    while state.observed_len - state.valid_len >= 4 {
        let mut bytes = [0; 4];
        file.read_exact(&mut bytes)?;
        let length = u32::from_le_bytes(bytes) as u64;
        if length == 0 || length > FRAME_LIMIT {
            return Err(invalid("invalid encrypted journal frame length"));
        }
        if state.observed_len - state.valid_len - 4 < length {
            break;
        }
        let mut encrypted = vec![0; length as usize];
        file.read_exact(&mut encrypted)?;
        let digest = hash(&encrypted);
        state.prefix_hash.update(bytes);
        state.prefix_hash.update(&encrypted);
        let decoded = protected(&encrypted, false)?;
        drop(encrypted);
        let frame: Frame = serde_options()
            .deserialize(decoded.bytes())
            .map_err(io::Error::other)?;
        drop(decoded);
        let base = *anchor.get_or_insert(frame.base);
        if frame.base != base
            || frame.before != state.previous
            || frame.seq
                != state
                    .seq
                    .checked_add(1)
                    .ok_or_else(|| invalid("journal sequence overflow"))?
        {
            return Err(invalid("journal chain mismatch"));
        }
        last_checkpoint = None;
        match frame.change {
            Change::Delta(delta) => {
                if base == actual_base && !history.apply_delta(delta) {
                    return Err(invalid("invalid history delta"));
                }
            }
            Change::Checkpoint { target } => {
                last_checkpoint = Some(target);
            }
        }
        state.previous = digest;
        state.seq = frame.seq;
        state.valid_len += 4 + length;
    }
    if let Some(base) = anchor {
        if base != actual_base {
            if last_checkpoint != Some(actual_base) {
                return Err(invalid(
                    "legacy checkpoint changed without matching journal finalizer",
                ));
            }
            // Crash (or a failed unlink) after replacing BUFFER01 and before
            // removing its old journal: the authenticated final marker proves
            // the new baseline already contains the latest committed history.
            state.checkpoint_on_disk = true;
        }
    }
    state.committed = history.version();
    Ok((history, state))
}

impl JournalStore {
    fn remove_finished_checkpoint(&mut self) -> io::Result<()> {
        if !self.checkpoint_on_disk {
            return Ok(());
        }
        // Never unlink an unexpectedly replaced or extended journal: preserve
        // it for diagnosis. We own this exact file only after chain validation.
        match metadata(&self.journal_path) {
            Ok(m) if m.len() == self.observed_len => {
                let mut stream = File::open(&self.journal_path)?.take(self.valid_len);
                let mut observed = Sha256::new();
                let mut buf = [0; 64 * 1024];
                let mut len = 0u64;
                loop {
                    let n = stream.read(&mut buf)?;
                    if n == 0 {
                        break;
                    }
                    observed.update(&buf[..n]);
                    len += n as u64;
                }
                if len != self.valid_len
                    || observed.finalize() != self.prefix_hash.clone().finalize()
                {
                    return Err(invalid("journal prefix changed before cleanup"));
                }
                drop(stream);
                std::fs::remove_file(&self.journal_path)?;
            }
            Ok(_) => return Err(invalid("journal unexpectedly changed after checkpoint")),
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
        self.previous = ZERO;
        self.seq = 0;
        self.valid_len = 0;
        self.observed_len = 0;
        self.checkpoint_on_disk = false;
        self.prefix_hash = Sha256::new();
        Ok(())
    }

    fn encoded(&self, change: Change) -> io::Result<DpapiBlob> {
        let frame = Frame {
            base: self.base,
            before: self.previous,
            seq: self
                .seq
                .checked_add(1)
                .ok_or_else(|| invalid("journal sequence overflow"))?,
            change,
        };
        let payload = serde_options()
            .serialize(&frame)
            .map_err(io::Error::other)?;
        protected(&payload, true)
    }

    fn append(&mut self, encrypted: DpapiBlob) -> io::Result<()> {
        if self.poisoned {
            return Err(invalid("journal must be reopened after failed repair"));
        }
        if self.checkpoint_on_disk {
            return Err(invalid("checkpoint cleanup incomplete"));
        }
        let extra = if self.valid_len == 0 {
            JOURNAL.len() as u64
        } else {
            0
        };
        let length = encrypted.bytes().len() as u64;
        let end = self.valid_len + extra + 4 + length;
        if length == 0 || length > FRAME_LIMIT || end > JOURNAL_LIMIT {
            return Err(invalid("journal frame exceeds limit"));
        }
        let parent = self
            .journal_path
            .parent()
            .ok_or_else(|| invalid("missing journal parent"))?;
        create_dir_all(parent)?;
        let mut opts = OpenOptions::new();
        opts.read(true).write(true);
        if self.observed_len == 0 {
            opts.create(true);
        } // a first write, or a zero-byte tail recovered on startup
        let mut file = opts.open(&self.journal_path)?;
        if file.metadata()?.len() != self.observed_len {
            return Err(invalid("journal unexpectedly changed"));
        }
        // Discard only the incomplete tail observed during authenticated replay.
        if self.observed_len != self.valid_len {
            file.set_len(self.valid_len)?;
            file.sync_all()?;
            self.observed_len = self.valid_len;
        }
        file.seek(SeekFrom::Start(self.valid_len))?;
        let written = (|| -> io::Result<()> {
            if self.valid_len == 0 {
                file.write_all(JOURNAL)?;
            }
            file.write_all(&(length as u32).to_le_bytes())?;
            file.write_all(encrypted.bytes())?;
            file.sync_all()
        })();
        if let Err(e) = written {
            // A failed append cannot advance the acknowledged chain. If the
            // rollback fails, never issue another write over unverified data.
            if file
                .set_len(self.valid_len)
                .and_then(|_| file.sync_all())
                .is_err()
            {
                self.poisoned = true;
            }
            return Err(e);
        }
        if self.valid_len == 0 {
            self.prefix_hash.update(JOURNAL);
        }
        self.prefix_hash.update((length as u32).to_le_bytes());
        self.prefix_hash.update(encrypted.bytes());
        self.previous = hash(encrypted.bytes());
        self.seq += 1;
        self.valid_len = end;
        self.observed_len = end;
        Ok(())
    }

    fn base_unchanged(&self) -> io::Result<()> {
        let actual = match File::open(&self.base_path) {
            Ok(f) => {
                if f.metadata()?.len() > FRAME_LIMIT {
                    return Err(invalid("legacy history exceeds limit"));
                }
                let mut reader = f.take(FRAME_LIMIT + 1);
                let mut digest = Sha256::new();
                let mut buf = [0; 64 * 1024];
                let mut total = 0u64;
                loop {
                    let n = reader.read(&mut buf)?;
                    if n == 0 {
                        break;
                    }
                    digest.update(&buf[..n]);
                    total += n as u64;
                }
                if total > FRAME_LIMIT {
                    return Err(invalid("legacy history grew past limit"));
                }
                digest.finalize().into()
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => ZERO,
            Err(e) => return Err(e),
        };
        if actual != self.base {
            return Err(invalid("legacy history was modified externally"));
        }
        Ok(())
    }

    fn checkpoint(&mut self, history: &History) -> io::Result<()> {
        self.remove_finished_checkpoint()?;
        if self.poisoned {
            return Err(invalid("journal repair required"));
        }
        if self.valid_len == 0 && history.version() == self.committed {
            return Ok(());
        }
        // Prepare the exactly legacy-compatible encrypted checkpoint, then
        // durably record its digest before the atomic rename. Failure at any
        // boundary leaves the old baseline + authenticated journal intact.
        self.base_unchanged()?;
        let (temp, target) = prepare_checkpoint(&self.base_path, history)?;
        let marker = self.encoded(Change::Checkpoint { target })?;
        self.append(marker)?;
        self.base_unchanged()?;
        move_checkpoint(&temp, &self.base_path)?;
        self.base = target;
        self.committed = history.version();
        self.checkpoint_on_disk = true;
        self.remove_finished_checkpoint()
    }

    fn save(&mut self, history: &History) -> io::Result<()> {
        self.remove_finished_checkpoint()?;
        if self.poisoned {
            return Err(invalid("journal repair required"));
        }
        if let Some(delta) = history.delta_from(&self.committed) {
            let encrypted = self.encoded(Change::Delta(delta))?;
            let expected = self.valid_len
                + JOURNAL.len() as u64
                + 4
                + encrypted.bytes().len() as u64
                + CHECKPOINT_RESERVE;
            if expected > JOURNAL_LIMIT {
                drop(encrypted);
                return self.checkpoint(history);
            }
            self.append(encrypted)?;
            self.committed = history.version();
        }
        if self.valid_len > COMPACT_AT {
            self.checkpoint(history)?;
        }
        Ok(())
    }
}

#[derive(Default)]
struct Pending {
    newest: Option<History>,
    closed: bool,
    finish: Option<std::sync::mpsc::SyncSender<bool>>,
}
// Exactly one active snapshot and one replaceable pending snapshot. The old
// unbounded mpsc could retain many evicted original pictures until an I/O stall
// cleared. This preserves existing latest-state coalescing without dropping an
// entry that is still in the latest history or introducing a debounce delay.
pub struct Writer {
    shared: Arc<(Mutex<Pending>, Condvar)>,
    worker: Option<JoinHandle<bool>>,
}
impl Writer {
    pub fn start(mut store: JournalStore, report: impl Fn(bool) + Send + 'static) -> Self {
        let shared = Arc::new((Mutex::new(Pending::default()), Condvar::new()));
        let reader = Arc::clone(&shared);
        let worker = thread::spawn(move || {
            let (lock, wake) = &*reader;
            loop {
                let (latest, closed, finish) = {
                    let mut s = wake
                        .wait_while(lock.lock().unwrap(), |s| s.newest.is_none() && !s.closed)
                        .unwrap();
                    (s.newest.take(), s.closed, s.finish.take())
                };
                if let Some(history) = latest {
                    let result = store.save(&history).and_then(|_| {
                        if finish.is_some() {
                            store.checkpoint(&history)
                        } else {
                            Ok(())
                        }
                    });
                    report(result.is_ok());
                    if let Some(reply) = finish {
                        let ok = result.is_ok();
                        let _ = reply.send(ok);
                        // A failed legacy finalizer leaves the resident writer
                        // alive. Do NOT allow an installer to downgrade to an
                        // older build while newest history is only in the WAL.
                        if ok {
                            return true;
                        }
                    }
                    if closed {
                        return result.is_ok();
                    }
                } else if closed {
                    return true;
                }
            }
        });
        Self {
            shared,
            worker: Some(worker),
        }
    }
    pub fn submit(&self, history: &History) {
        let (lock, wake) = &*self.shared;
        let mut s = lock.lock().unwrap();
        if !s.closed {
            s.newest = Some(history.clone());
            wake.notify_one();
        }
    }
    // The regular --exit and updater shutdown path produces old-format data,
    // so old builds can read every successfully checkpointed entry on downgrade.
    // A hard-killed process instead recovers the last durable delta in new Clip.
    pub fn finish(&mut self, history: &History) -> bool {
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        {
            let (lock, wake) = &*self.shared;
            let mut s = lock.lock().unwrap();
            if s.closed || self.worker.as_ref().is_none_or(|w| w.is_finished()) {
                return false;
            }
            s.newest = Some(history.clone());
            s.finish = Some(tx);
            wake.notify_one();
        }
        loop {
            match rx.recv_timeout(std::time::Duration::from_millis(100)) {
                Ok(true) => break,
                Ok(false) | Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => return false,
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                    if self.worker.as_ref().is_none_or(|w| w.is_finished()) {
                        return false;
                    }
                }
            }
        }
        let result = self
            .worker
            .take()
            .and_then(|w| w.join().ok())
            .unwrap_or(false);
        self.shared.0.lock().unwrap().closed = true;
        result
    }
}
impl Drop for Writer {
    fn drop(&mut self) {
        {
            let (lock, wake) = &*self.shared;
            let mut s = lock.lock().unwrap();
            s.closed = true;
            wake.notify_one();
        }
        if let Some(w) = self.worker.take() {
            let _ = w.join();
        }
    }
}

// The result of CryptProtectData/UnprotectData is a LocalAlloc allocation.
// Borrow that allocation directly until the synchronous file/serde operation
// finishes instead of adding a second whole-history allocation at peak RAM.
struct DpapiBlob {
    ptr: *mut u8,
    len: usize,
}
impl DpapiBlob {
    fn bytes(&self) -> &[u8] {
        unsafe { slice::from_raw_parts(self.ptr, self.len) }
    }
}
impl Drop for DpapiBlob {
    fn drop(&mut self) {
        unsafe {
            LocalFree(self.ptr.cast());
        }
    }
}
fn protected(input: &[u8], encrypt: bool) -> io::Result<DpapiBlob> {
    let input = CRYPT_INTEGER_BLOB {
        cbData: u32::try_from(input.len()).map_err(|_| invalid("DPAPI size overflow"))?,
        pbData: input.as_ptr().cast_mut(),
    };
    let mut output = CRYPT_INTEGER_BLOB {
        cbData: 0,
        pbData: null_mut(),
    };
    unsafe {
        let ok = if encrypt {
            CryptProtectData(
                &input,
                windows_sys::w!("Buffer"),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        } else {
            CryptUnprotectData(
                &input,
                null_mut(),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        if output.pbData.is_null() {
            return Err(invalid("DPAPI returned no data"));
        }
        Ok(DpapiBlob {
            ptr: output.pbData,
            len: output.cbData as usize,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rust_clipboard::{Format, Kind, Payload};
    fn add(h: &mut History, text: &str) -> u64 {
        h.record(Payload(vec![Format {
            kind: Kind::Text,
            bytes: text
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes)
                .collect(),
        }]))
    }
    fn large(h: &mut History, n: u8) -> u64 {
        h.record(Payload(vec![Format {
            kind: Kind::Png,
            bytes: vec![n; 2 * 1024 * 1024],
        }]))
    }
    fn equal(a: &History, b: &History) {
        assert_eq!(
            serde_options().serialize(a).unwrap(),
            serde_options().serialize(b).unwrap()
        );
    }
    #[test]
    fn private_delta_replay_and_normal_legacy_checkpoint() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut history, mut journal) = open(&path).unwrap();
        let key = large(&mut history, 42);
        let secret = "Synthetic history with private contents";
        add(&mut history, secret);
        journal.save(&history).unwrap();
        let initial = journal.valid_len;
        for n in 0..10 {
            add(&mut history, &format!("Line {n}"));
            journal.save(&history).unwrap();
        }
        assert!(
            journal.valid_len - initial < 100 * 1024,
            "small text must never rewrite the 2 MiB image"
        );
        assert!(history.toggle_pin(key));
        journal.save(&history).unwrap();
        let bytes = read(&journal.journal_path).unwrap();
        assert!(!bytes.windows(secret.len()).any(|s| s == secret.as_bytes()));
        drop(journal);
        let (recovered, mut journal) = open(&path).unwrap();
        equal(&history, &recovered);
        journal.checkpoint(&history).unwrap();
        assert!(!journal.journal_path.exists());
        let (legacy, _) = load_legacy(&path).unwrap();
        equal(&history, &legacy);
    }
    #[test]
    fn incomplete_tail_is_replayed_without_replacing_completed_corruption() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut h, mut j) = open(&path).unwrap();
        add(&mut h, "one");
        j.save(&h).unwrap();
        let expected = h.clone();
        let last = j.valid_len;
        add(&mut h, "two");
        let second = j
            .encoded(Change::Delta(h.delta_from(&j.committed).unwrap()))
            .unwrap();
        {
            let mut f = OpenOptions::new()
                .append(true)
                .open(&j.journal_path)
                .unwrap();
            f.write_all(&(second.bytes().len() as u32).to_le_bytes())
                .unwrap();
            f.write_all(&second.bytes()[..10]).unwrap();
            f.sync_all().unwrap();
        }
        let (replayed, mut reopened) = open(&path).unwrap();
        equal(&expected, &replayed);
        assert_eq!(reopened.valid_len, last);
        reopened.save(&h).unwrap();
        let (replayed, _) = open(&path).unwrap();
        equal(&h, &replayed);
        let wal = reopened.journal_path.clone();
        let mut bytes = read(&wal).unwrap();
        let p = bytes.len() - 32;
        bytes[p] ^= 0x40;
        std::fs::write(&wal, &bytes).unwrap();
        assert!(open(&path).is_err());
        assert_eq!(read(&wal).unwrap(), bytes);
    }
    #[test]
    fn checkpoint_crash_before_and_after_atomic_replace() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut h, mut j) = open(&path).unwrap();
        add(&mut h, "one");
        j.save(&h).unwrap();
        let (temp, target) = prepare_checkpoint(&path, &h).unwrap();
        let marker = j.encoded(Change::Checkpoint { target }).unwrap();
        j.append(marker).unwrap();
        // Before rename the old baseline is absent: replay the full journal.
        let (recovered, _) = open(&path).unwrap();
        equal(&h, &recovered);
        move_checkpoint(&temp, &path).unwrap(); // crash before deleting the WAL
        let (recovered, mut repaired) = open(&path).unwrap();
        equal(&h, &recovered);
        assert!(repaired.checkpoint_on_disk);
        add(&mut h, "after checkpoint");
        repaired.save(&h).unwrap();
        let (replayed, _) = open(&path).unwrap();
        equal(&h, &replayed);
        // A legacy edit without our authenticated checkpoint marker is a
        // conflict. Neither old nor new data is to be overwritten.
        let mut foreign = h.clone();
        add(&mut foreign, "old writer");
        let (temp, _) = prepare_checkpoint(&path, &foreign).unwrap();
        move_checkpoint(&temp, &path).unwrap();
        let before = read(&repaired.journal_path).unwrap();
        assert!(open(&path).is_err());
        assert_eq!(read(&repaired.journal_path).unwrap(), before);
    }
    #[test]
    fn locked_write_keeps_previous_generation_and_bounded_latest_recovers() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut h, mut j) = open(&path).unwrap();
        add(&mut h, "base");
        j.save(&h).unwrap();
        let expected = h.clone();
        let lock = OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(&j.journal_path)
            .unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let mut writer = Writer::start(j, move |ok| {
            let _ = tx.send(ok);
        });
        add(&mut h, "blocked");
        writer.submit(&h);
        assert!(!rx.recv_timeout(std::time::Duration::from_secs(5)).unwrap());
        drop(lock);
        let (unchanged, _) = open(&path).unwrap();
        equal(&expected, &unchanged);
        for n in 0..20 {
            add(&mut h, &format!("distinct {n}"));
            writer.submit(&h);
            assert!(writer.shared.0.lock().unwrap().newest.iter().count() <= 1);
        }
        assert!(writer.finish(&h));
        let (legacy, _) = load_legacy(&path).unwrap();
        equal(&h, &legacy);
    }
    #[test]
    fn blocked_legacy_checkpoint_keeps_new_durable_journal_state() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut h, mut j) = open(&path).unwrap();
        add(&mut h, "base");
        j.save(&h).unwrap();
        j.checkpoint(&h).unwrap();
        let baseline = read(&path).unwrap();
        let lock = OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(&path)
            .unwrap();
        add(&mut h, "durable new text");
        j.save(&h).unwrap();
        assert!(j.checkpoint(&h).is_err());
        drop(lock);
        assert_eq!(read(&path).unwrap(), baseline);
        let (recovered, mut j) = open(&path).unwrap();
        equal(&h, &recovered);
        j.checkpoint(&h).unwrap();
        let (legacy, _) = load_legacy(&path).unwrap();
        equal(&h, &legacy);
    }

    #[test]
    fn finalizer_must_not_approve_downgrade_until_checkpoint_is_durable() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut h, mut j) = open(&path).unwrap();
        add(&mut h, "older baseline");
        j.save(&h).unwrap();
        j.checkpoint(&h).unwrap();
        let lock = OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(&path)
            .unwrap();
        let mut writer = Writer::start(j, |_| {});
        add(&mut h, "new durable item");
        assert!(!writer.finish(&h));
        assert!(writer.worker.is_some());
        drop(lock);
        let (recovered, _) = open(&path).unwrap();
        equal(&h, &recovered);
        add(&mut h, "after unlock");
        assert!(writer.finish(&h));
        let (legacy, _) = load_legacy(&path).unwrap();
        equal(&h, &legacy);
    }
    #[test]
    fn stalled_writer_never_retains_evicted_pending_entries() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut h, j) = open(&path).unwrap();
        let (started_tx, started_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let first = std::sync::atomic::AtomicBool::new(true);
        let mut writer = Writer::start(j, move |ok| {
            assert!(ok);
            if first.swap(false, std::sync::atomic::Ordering::SeqCst) {
                started_tx.send(()).unwrap();
                release_rx.recv_timeout(std::time::Duration::from_secs(12)).unwrap();
            }
        });
        add(&mut h, "first active snapshot");
        writer.submit(&h);
        started_rx.recv_timeout(std::time::Duration::from_secs(8)).unwrap();
        let key = add(&mut h, "evicted pending-only item");
        let weak = Arc::downgrade(&h.entries.iter().find(|e| e.id == key).unwrap().payload);
        writer.submit(&h);
        for n in 0..190 {
            add(&mut h, &format!("distinct newer {n}"));
            writer.submit(&h);
        }
        let evicted = !h.entries.iter().any(|e| e.id == key);
        let reclaimed = weak.upgrade().is_none();
        release_tx.send(()).unwrap();
        assert!(evicted);
        assert!(reclaimed, "evicted clipboard original is retained by an obsolete queue snapshot");
        assert!(writer.finish(&h));
        let (legacy, _) = load_legacy(&path).unwrap();
        equal(&h, &legacy);
    }

    #[test]
    fn locked_checkpoint_never_allows_unbounded_journal_growth() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.dat");
        let (mut h, mut j) = open(&path).unwrap();
        add(&mut h, "original baseline");
        j.save(&h).unwrap();
        j.checkpoint(&h).unwrap();
        let lock = OpenOptions::new().read(true).share_mode(0).open(&path).unwrap();
        let mut refused = 0;
        for n in 1..22 {
            h.record(Payload(vec![Format { kind: Kind::Png, bytes: vec![n; 16 * 1024 * 1024] }]));
            if j.save(&h).is_err() { refused += 1; }
            assert!(metadata(&j.journal_path).unwrap().len() <= JOURNAL_LIMIT);
        }
        assert!(refused > 0);
        assert!(metadata(&j.journal_path).unwrap().len() > COMPACT_AT);
        drop(lock);
        j.save(&h).unwrap();
        j.checkpoint(&h).unwrap();
        let (legacy, _) = load_legacy(&path).unwrap();
        equal(&h, &legacy);
        assert!(!j.journal_path.exists());
    }

}
