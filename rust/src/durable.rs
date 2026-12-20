//! Durable storage for one channel: the core's records and the message
//! history, in one directory.
//!
//! A write returns only once it would survive a power cut:
//!
//! - A record is written to `<name>.tmp`, synced, renamed over `<name>`, and
//!   the directory synced. A delete removes the file and syncs the
//!   directory. A directory created on the way is synced into its parent.
//! - History is one append-only log of checked entries, each appended and
//!   synced. It keeps the newest [`HISTORY_LIMIT`] entries: once the log
//!   holds twice that, it is rewritten to the newest [`HISTORY_LIMIT`] the
//!   same way as a record.
//!
//! The filesystem is the [`Fs`] trait, so tests can stop it at any step and
//! keep only what was made durable.

use std::io;
use std::path::{Path, PathBuf};

/// History entries kept.
pub const HISTORY_LIMIT: usize = 1000;

const RECORDS: &str = "records";
const HISTORY: &str = "history.log";
const HISTORY_TMP: &str = "history.log.tmp";

/// The filesystem operations the store needs. Every mutating call is either
/// done or not done; durability is only what the sync calls promise.
pub(crate) trait Fs {
    /// Creates one directory; its name is durable only after `sync_dir` of
    /// the parent.
    fn create_dir(&mut self, p: &Path) -> io::Result<()>;
    /// Creates or truncates `p`, writes `data` and syncs the file's data.
    /// The name is durable only after `sync_dir` of the parent.
    fn write_sync(&mut self, p: &Path, data: &[u8]) -> io::Result<()>;
    /// Appends `data` to an existing file and syncs its data.
    fn append_sync(&mut self, p: &Path, data: &[u8]) -> io::Result<()>;
    fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()>;
    fn remove(&mut self, p: &Path) -> io::Result<()>;
    /// Makes the entries of directory `p` durable.
    fn sync_dir(&mut self, p: &Path) -> io::Result<()>;
    fn exists(&self, p: &Path) -> bool;
    fn read(&self, p: &Path) -> io::Result<Vec<u8>>;
    /// Names in directory `p`.
    fn list(&self, p: &Path) -> io::Result<Vec<String>>;
}

/// The real filesystem.
pub(crate) struct StdFs;

#[cfg(target_vendor = "apple")]
fn full_sync(f: &std::fs::File) -> io::Result<()> {
    use std::os::fd::AsRawFd;
    // fsync does not flush the drive cache on Apple platforms; F_FULLFSYNC
    // does. Some filesystems refuse it; fall back to fsync there.
    // SAFETY: fcntl on an open descriptor with no pointer arguments.
    let r = unsafe { libc::fcntl(f.as_raw_fd(), libc::F_FULLFSYNC) };
    if r == -1 {
        f.sync_all()
    } else {
        Ok(())
    }
}

#[cfg(not(target_vendor = "apple"))]
fn full_sync(f: &std::fs::File) -> io::Result<()> {
    f.sync_all()
}

impl Fs for StdFs {
    fn create_dir(&mut self, p: &Path) -> io::Result<()> {
        match std::fs::create_dir(p) {
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => Ok(()),
            r => r,
        }
    }

    fn write_sync(&mut self, p: &Path, data: &[u8]) -> io::Result<()> {
        use std::io::Write;
        let mut f = std::fs::File::create(p)?;
        f.write_all(data)?;
        full_sync(&f)
    }

    fn append_sync(&mut self, p: &Path, data: &[u8]) -> io::Result<()> {
        use std::io::Write;
        let mut f = std::fs::OpenOptions::new().append(true).open(p)?;
        f.write_all(data)?;
        full_sync(&f)
    }

    fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()> {
        std::fs::rename(from, to)
    }

    fn remove(&mut self, p: &Path) -> io::Result<()> {
        std::fs::remove_file(p)
    }

    #[cfg(unix)]
    fn sync_dir(&mut self, p: &Path) -> io::Result<()> {
        full_sync(&std::fs::File::open(p)?)
    }

    // Windows cannot open a directory as a file without extra flags, and
    // NTFS journals renames and deletes. Nothing to do.
    #[cfg(not(unix))]
    fn sync_dir(&mut self, _p: &Path) -> io::Result<()> {
        Ok(())
    }

    fn exists(&self, p: &Path) -> bool {
        p.exists()
    }

    fn read(&self, p: &Path) -> io::Result<Vec<u8>> {
        std::fs::read(p)
    }

    fn list(&self, p: &Path) -> io::Result<Vec<String>> {
        let mut out = Vec::new();
        for e in std::fs::read_dir(p)? {
            if let Some(n) = e?.file_name().to_str() {
                out.push(n.to_string());
            }
        }
        Ok(out)
    }
}

/// The record file name for a key: class, then the id in hex.
pub(crate) fn record_name(class: u8, id: &[u8]) -> String {
    let mut s = format!("{class}-");
    for b in id {
        s.push_str(&format!("{b:02x}"));
    }
    s
}

fn parse_record_name(name: &str) -> Option<(u8, Vec<u8>)> {
    let (c, h) = name.split_once('-')?;
    if c.is_empty() || c.len() > 3 || !c.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let class: u8 = c.parse().ok()?;
    if h.len() != 32 || !h.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return None;
    }
    let id = (0..16)
        .map(|i| u8::from_str_radix(&h[2 * i..2 * i + 2], 16).ok())
        .collect::<Option<Vec<u8>>>()?;
    Some((class, id))
}

/// CRC-32 (IEEE), bitwise.
fn crc32(data: &[u8]) -> u32 {
    let mut c = !0u32;
    for &b in data {
        c ^= u32::from(b);
        for _ in 0..8 {
            c = if c & 1 != 0 {
                (c >> 1) ^ 0xEDB8_8320
            } else {
                c >> 1
            };
        }
    }
    !c
}

/// One log entry on disk: length of body (2), CRC-32 of body (4), body.
fn frame(body: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(6 + body.len());
    out.extend_from_slice(&(body.len() as u16).to_le_bytes());
    out.extend_from_slice(&crc32(body).to_le_bytes());
    out.extend_from_slice(body);
    out
}

/// Bodies of a log, oldest first, and the length of the good prefix. Stops
/// at the first torn or damaged entry.
fn unframe(log: &[u8]) -> (Vec<Vec<u8>>, usize) {
    let mut out = Vec::new();
    let mut at = 0;
    while log.len() >= at + 6 {
        let n = usize::from(u16::from_le_bytes([log[at], log[at + 1]]));
        let crc = u32::from_le_bytes([log[at + 2], log[at + 3], log[at + 4], log[at + 5]]);
        let Some(body) = log.get(at + 6..at + 6 + n) else {
            break;
        };
        if crc32(body) != crc {
            break;
        }
        out.push(body.to_vec());
        at += 6 + n;
    }
    (out, at)
}

/// A stored record: class, id, value.
pub(crate) type Stored = (u8, Vec<u8>, Vec<u8>);

/// One channel's directory.
pub(crate) struct ChannelDir<F: Fs> {
    fs: F,
    dir: PathBuf,
    records: PathBuf,
    history_len: usize,
    /// Bytes of whole, acknowledged entries in the log.
    history_bytes: usize,
    /// Set when a history write failed: the log may end in bytes that are
    /// not a whole entry, or in one that was not acknowledged. Holds the
    /// good length to cut back to, when known.
    history_repair: Option<Option<usize>>,
    /// Next entry count at which a compacted log is rewritten, set from
    /// twice the entries just kept (with a floor).
    entry_limit: Option<usize>,
}

impl<F: Fs> ChannelDir<F> {
    /// Opens `dir`, creating it and its parents durably if needed.
    pub fn open(fs: F, dir: &Path) -> io::Result<Self> {
        let mut s = Self::unopened(fs, dir);
        s.init()?;
        Ok(s)
    }

    fn unopened(fs: F, dir: &Path) -> Self {
        ChannelDir {
            fs,
            dir: dir.to_path_buf(),
            records: dir.join(RECORDS),
            history_len: 0,
            history_bytes: 0,
            history_repair: None,
            entry_limit: None,
        }
    }

    fn init(&mut self) -> io::Result<()> {
        ensure_dir(&mut self.fs, &self.dir)?;
        ensure_dir(&mut self.fs, &self.records)?;
        self.repair_history(None)
    }

    /// Cuts the log back to its good prefix (and to `limit` bytes, if
    /// given), durably, so a torn or unacknowledged entry is only ever the
    /// last and nothing is appended after it.
    fn repair_history(&mut self, limit: Option<usize>) -> io::Result<()> {
        let p = self.dir.join(HISTORY);
        if !self.fs.exists(&p) {
            self.history_len = 0;
            self.history_bytes = 0;
            return Ok(());
        }
        let log = self.fs.read(&p)?;
        let (_, good) = unframe(&log);
        let keep = limit.map_or(good, |l| l.min(good));
        if keep < log.len() {
            let tmp = self.dir.join(HISTORY_TMP);
            self.fs.write_sync(&tmp, &log[..keep])?;
            self.fs.rename(&tmp, &p)?;
            self.fs.sync_dir(&self.dir)?;
        }
        self.history_len = unframe(&log[..keep]).0.len();
        self.history_bytes = keep;
        Ok(())
    }

    #[cfg(test)]
    pub fn into_fs(self) -> F {
        self.fs
    }

    /// Every stored record, `(class, id, value)`. Leftover temp files and
    /// other names are ignored.
    pub fn load_records(&self) -> io::Result<Vec<Stored>> {
        let mut out = Vec::new();
        let mut names = self.fs.list(&self.records)?;
        names.sort();
        for n in names {
            if let Some((class, id)) = parse_record_name(&n) {
                out.push((class, id, self.fs.read(&self.records.join(&n))?));
            }
        }
        Ok(out)
    }

    /// Stores `value` under the key durably; an empty value deletes it.
    pub fn write_record(&mut self, class: u8, id: &[u8], value: &[u8]) -> io::Result<()> {
        let name = record_name(class, id);
        let path = self.records.join(&name);
        if value.is_empty() {
            if self.fs.exists(&path) {
                self.fs.remove(&path)?;
            }
            return self.fs.sync_dir(&self.records);
        }
        let tmp = self.records.join(format!("{name}.tmp"));
        self.fs.write_sync(&tmp, value)?;
        self.fs.rename(&tmp, &path)?;
        self.fs.sync_dir(&self.records)
    }

    fn history_raw(&self) -> io::Result<Vec<Vec<u8>>> {
        let p = self.dir.join(HISTORY);
        if !self.fs.exists(&p) {
            return Ok(Vec::new());
        }
        Ok(unframe(&self.fs.read(&p)?).0)
    }

    /// Every whole entry body in the log, oldest first, without trimming.
    pub fn load_log(&self) -> io::Result<Vec<Vec<u8>>> {
        self.history_raw()
    }

    /// History entry bodies, oldest first, at most [`HISTORY_LIMIT`].
    pub fn load_history(&self) -> io::Result<Vec<Vec<u8>>> {
        let mut all = self.history_raw()?;
        let drop = all.len().saturating_sub(HISTORY_LIMIT);
        all.drain(..drop);
        Ok(all)
    }

    /// Appends one entry durably.
    pub fn append_history(&mut self, body: &[u8]) -> io::Result<()> {
        self.append_entry_with(body, 2 * HISTORY_LIMIT, false, |mut all| {
            let drop = all.len().saturating_sub(HISTORY_LIMIT);
            all.drain(..drop);
            all
        })
    }

    /// Appends one entry durably, compacting the whole log through [keep]
    /// when it would reach `compact_at` entries. With `grow_on_open`, a log
    /// reopened near or above `compact_at` first doubles its current length,
    /// so it compacts after the same number of appends as before the reopen.
    pub fn append_entry_with(
        &mut self,
        body: &[u8],
        compact_at: usize,
        grow_on_open: bool,
        keep: impl FnOnce(Vec<Vec<u8>>) -> Vec<Vec<u8>>,
    ) -> io::Result<()> {
        if body.len() > usize::from(u16::MAX) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "entry too long",
            ));
        }
        if let Some(limit) = self.history_repair {
            self.repair_history(limit)?;
            self.history_repair = None;
        }
        // After a failed plain append, cut back to the entries before it;
        // after a failed rewrite, to whatever whole entries the log holds.
        let limit = match self.entry_limit {
            Some(limit) => limit,
            None => {
                let limit = if grow_on_open {
                    compact_at.max(self.history_len.saturating_mul(2))
                } else {
                    compact_at
                }
                .max(1);
                self.entry_limit = Some(limit);
                limit
            }
        };
        let compacting = self.history_len + 1 >= limit;
        let good =
            (!compacting && self.fs.exists(&self.dir.join(HISTORY))).then_some(self.history_bytes);
        let r = if compacting {
            let mut all = self.history_raw()?;
            all.push(body.to_vec());
            let kept = keep(all);
            let n = kept.len();
            let r = self.replace_history(kept);
            if r.is_ok() {
                self.entry_limit = Some((n * 2).max(compact_at));
            }
            r
        } else {
            self.append_framed(body)
        };
        if r.is_err() {
            self.history_repair = Some(good);
        }
        r
    }

    /// Replaces the whole log with [keep] durably, used to prune a channel.
    pub fn rewrite_log(&mut self, keep: Vec<Vec<u8>>) -> io::Result<()> {
        if let Some(limit) = self.history_repair {
            self.repair_history(limit)?;
            self.history_repair = None;
        }
        let good = self
            .fs
            .exists(&self.dir.join(HISTORY))
            .then_some(self.history_bytes);
        let r = self.replace_history(keep);
        if r.is_err() {
            self.history_repair = Some(good);
        } else {
            self.entry_limit = None;
        }
        r
    }

    fn replace_history(&mut self, keep: Vec<Vec<u8>>) -> io::Result<()> {
        let p = self.dir.join(HISTORY);
        let mut log = Vec::new();
        for b in &keep {
            log.extend(frame(b));
        }
        let tmp = self.dir.join(HISTORY_TMP);
        self.fs.write_sync(&tmp, &log)?;
        self.fs.rename(&tmp, &p)?;
        self.fs.sync_dir(&self.dir)?;
        self.history_len = keep.len();
        self.history_bytes = log.len();
        Ok(())
    }

    fn append_framed(&mut self, body: &[u8]) -> io::Result<()> {
        let p = self.dir.join(HISTORY);
        let f = frame(body);
        if self.fs.exists(&p) {
            self.fs.append_sync(&p, &f)?;
        } else {
            let tmp = self.dir.join(HISTORY_TMP);
            self.fs.write_sync(&tmp, &f)?;
            self.fs.rename(&tmp, &p)?;
            self.fs.sync_dir(&self.dir)?;
        }
        self.history_len += 1;
        self.history_bytes += f.len();
        Ok(())
    }
}

/// Creates `dir` and missing parents, syncing each new one into its parent.
fn ensure_dir<F: Fs>(fs: &mut F, dir: &Path) -> io::Result<()> {
    if fs.exists(dir) {
        return Ok(());
    }
    if let Some(parent) = dir.parent() {
        if !parent.as_os_str().is_empty() {
            ensure_dir(fs, parent)?;
        }
        fs.create_dir(dir)?;
        if !parent.as_os_str().is_empty() {
            fs.sync_dir(parent)?;
        }
        Ok(())
    } else {
        fs.create_dir(dir)
    }
}

#[cfg(test)]
mod tests {
    //! A filesystem that keeps names in a live and a durable namespace: a
    //! name reaches the durable one only when its directory is synced, file
    //! data when it is written with a sync. A crash at step N fails that
    //! step and every one after, then keeps only what was durable.

    use super::*;
    use std::collections::{BTreeMap, HashMap};

    #[derive(Clone, Copy, PartialEq, Debug)]
    enum Node {
        Dir,
        File(u64),
    }

    #[derive(Default)]
    struct MemFs {
        live: BTreeMap<PathBuf, Node>,
        durable: BTreeMap<PathBuf, Node>,
        data: HashMap<u64, Vec<u8>>,
        next: u64,
        step: usize,
        crash_at: Option<usize>,
        crashed: bool,
        /// An append that fails (crash or error) first writes this many of
        /// its bytes, as a torn write would.
        tear: usize,
        /// The next append writes `tear` bytes and fails without a crash,
        /// as a full disk would.
        fail_next_append: bool,
    }

    fn crash() -> io::Error {
        io::Error::other("crash")
    }

    impl MemFs {
        fn new() -> Self {
            let mut fs = MemFs::default();
            fs.live.insert(PathBuf::from("/"), Node::Dir);
            fs.durable.insert(PathBuf::from("/"), Node::Dir);
            fs
        }

        /// Counts a mutating step; fails it if the crash is due.
        fn step(&mut self) -> io::Result<()> {
            self.step += 1;
            if self.crashed || self.crash_at == Some(self.step) {
                self.crashed = true;
                return Err(crash());
            }
            Ok(())
        }

        fn parent_is_dir(&self, p: &Path) -> io::Result<()> {
            match p.parent().and_then(|d| self.live.get(d)) {
                Some(Node::Dir) => Ok(()),
                _ => Err(io::Error::from(io::ErrorKind::NotFound)),
            }
        }

        /// Power returns: only durable names survive, and only under
        /// directories that survived.
        fn recover(&mut self) {
            let mut d = self.durable.clone();
            loop {
                let orphans: Vec<PathBuf> = d
                    .keys()
                    .filter(|p| p.parent().is_some_and(|q| d.get(q) != Some(&Node::Dir)))
                    .cloned()
                    .collect();
                if orphans.is_empty() {
                    break;
                }
                for o in orphans {
                    d.remove(&o);
                }
            }
            self.durable = d.clone();
            self.live = d;
            self.crashed = false;
            self.crash_at = None;
        }
    }

    impl Fs for MemFs {
        fn create_dir(&mut self, p: &Path) -> io::Result<()> {
            self.step()?;
            self.parent_is_dir(p)?;
            self.live.insert(p.to_path_buf(), Node::Dir);
            Ok(())
        }

        fn write_sync(&mut self, p: &Path, data: &[u8]) -> io::Result<()> {
            self.step()?;
            self.parent_is_dir(p)?;
            self.next += 1;
            self.data.insert(self.next, data.to_vec());
            self.live.insert(p.to_path_buf(), Node::File(self.next));
            Ok(())
        }

        fn append_sync(&mut self, p: &Path, data: &[u8]) -> io::Result<()> {
            let failing = self.fail_next_append;
            self.fail_next_append = false;
            let crashing = self.step().is_err();
            if crashing || failing {
                if let Some(Node::File(id)) = self.live.get(p) {
                    let n = self.tear.min(data.len());
                    self.data.get_mut(id).unwrap().extend_from_slice(&data[..n]);
                }
                return Err(crash());
            }
            match self.live.get(p) {
                Some(Node::File(id)) => {
                    self.data.get_mut(id).unwrap().extend_from_slice(data);
                    Ok(())
                }
                _ => Err(io::Error::from(io::ErrorKind::NotFound)),
            }
        }

        fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()> {
            self.step()?;
            let n = self
                .live
                .remove(from)
                .ok_or(io::Error::from(io::ErrorKind::NotFound))?;
            self.live.insert(to.to_path_buf(), n);
            Ok(())
        }

        fn remove(&mut self, p: &Path) -> io::Result<()> {
            self.step()?;
            self.live
                .remove(p)
                .map(|_| ())
                .ok_or(io::Error::from(io::ErrorKind::NotFound))
        }

        fn sync_dir(&mut self, d: &Path) -> io::Result<()> {
            self.step()?;
            let under = |p: &Path| p.parent() == Some(d);
            self.durable.retain(|p, _| !under(p));
            for (p, n) in &self.live {
                if under(p) {
                    self.durable.insert(p.clone(), *n);
                }
            }
            Ok(())
        }

        fn exists(&self, p: &Path) -> bool {
            self.live.contains_key(p)
        }

        fn read(&self, p: &Path) -> io::Result<Vec<u8>> {
            match self.live.get(p) {
                Some(Node::File(id)) => Ok(self.data[id].clone()),
                _ => Err(io::Error::from(io::ErrorKind::NotFound)),
            }
        }

        fn list(&self, d: &Path) -> io::Result<Vec<String>> {
            Ok(self
                .live
                .keys()
                .filter(|p| p.parent() == Some(d))
                .filter_map(|p| p.file_name()?.to_str().map(String::from))
                .collect())
        }
    }

    const DIR: &str = "/data/app/channel";

    #[derive(Clone, Debug)]
    enum Op {
        Put(u8, Vec<u8>),
        Delete(u8),
        History(Vec<u8>),
    }

    /// The filesystem, records and history acknowledged, and the op in
    /// flight at the crash.
    type Outcome = (MemFs, BTreeMap<u8, Vec<u8>>, Vec<Vec<u8>>, Option<Op>);

    fn ops() -> Vec<Op> {
        vec![
            Op::Put(1, b"stream-1".to_vec()),
            Op::History(b"heard a".to_vec()),
            Op::Put(2, b"message".to_vec()),
            Op::Put(1, b"stream-2".to_vec()),
            Op::History(b"own b".to_vec()),
            Op::Delete(2),
            Op::History(b"state b".to_vec()),
            Op::Put(3, b"sync".to_vec()),
        ]
    }

    fn id(k: u8) -> Vec<u8> {
        vec![k; 16]
    }

    fn records(d: &ChannelDir<MemFs>) -> BTreeMap<u8, Vec<u8>> {
        d.load_records()
            .unwrap()
            .into_iter()
            .map(|(c, _, v)| (c, v))
            .collect()
    }

    /// Runs the ops with a crash at `crash_at`; returns what was acknowledged
    /// and the op in flight when it crashed.
    fn run(crash_at: Option<usize>, tear: usize) -> Outcome {
        let mut fs = MemFs::new();
        fs.crash_at = crash_at;
        fs.tear = tear;
        let mut acked = BTreeMap::new();
        let mut hist = Vec::new();
        let mut d = ChannelDir::unopened(fs, Path::new(DIR));
        if d.init().is_err() {
            // A crash while creating the directory: nothing acknowledged.
            return (d.into_fs(), acked, hist, None);
        }
        for op in ops() {
            let r = match &op {
                Op::Put(k, v) => d.write_record(*k, &id(*k), v),
                Op::Delete(k) => d.write_record(*k, &id(*k), &[]),
                Op::History(b) => d.append_history(b),
            };
            if r.is_err() {
                return (d.into_fs(), acked, hist, Some(op));
            }
            match op {
                Op::Put(k, v) => {
                    acked.insert(k, v);
                }
                Op::Delete(k) => {
                    acked.remove(&k);
                }
                Op::History(b) => hist.push(b),
            }
        }
        (d.into_fs(), acked, hist, None)
    }

    #[test]
    fn every_acknowledged_write_survives_a_crash_at_any_step() {
        let (fs, ..) = run(None, 0);
        let total = fs.step;
        assert!(total > 10);
        // A crashed append writes none, part of the header, or part of the
        // body of its entry.
        for tear in [0, 3, 9] {
            for n in 1..=total + 1 {
                check_crash(n, tear);
            }
        }
    }

    fn check_crash(n: usize, tear: usize) {
        {
            let (mut fs, acked, hist, inflight) = run(Some(n), tear);
            fs.recover();
            let mut d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
            let got = records(&d);
            for k in [1u8, 2, 3] {
                let before = acked.get(&k);
                let after = got.get(&k);
                let ok = after == before
                    || match &inflight {
                        Some(Op::Put(ik, v)) if *ik == k => after == Some(v),
                        Some(Op::Delete(ik)) if *ik == k => after.is_none(),
                        _ => false,
                    };
                assert!(ok, "crash at {n}: key {k} is {after:?}, acked {before:?}");
            }
            let h = d.load_history().unwrap();
            let extra = match &inflight {
                Some(Op::History(b)) => h.len() == hist.len() + 1 && h.last() == Some(b),
                _ => false,
            };
            assert!(
                h == hist || (extra && h[..hist.len()] == hist[..]),
                "crash at {n} tear {tear}: history {h:?}, acked {hist:?}"
            );
            // Whatever the crash left, an entry appended now is kept.
            d.append_history(b"after").unwrap();
            let d = ChannelDir::open(d.into_fs(), Path::new(DIR)).unwrap();
            let mut want = h.clone();
            want.push(b"after".to_vec());
            assert_eq!(
                d.load_history().unwrap(),
                want,
                "crash at {n} tear {tear}: entry after recovery lost"
            );
        }
    }

    #[test]
    fn a_rename_without_a_directory_sync_is_lost() {
        // Checks the model: what the store guards against does happen here.
        let mut fs = MemFs::new();
        fs.create_dir(Path::new("/d")).unwrap();
        fs.sync_dir(Path::new("/")).unwrap();
        fs.write_sync(Path::new("/d/a.tmp"), b"x").unwrap();
        fs.rename(Path::new("/d/a.tmp"), Path::new("/d/a")).unwrap();
        fs.recover();
        assert!(!fs.exists(Path::new("/d/a")));
    }

    #[test]
    fn a_leftover_temp_file_and_other_names_are_ignored() {
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        d.write_record(1, &id(1), b"v").unwrap();
        let mut fs = d.into_fs();
        let rec = PathBuf::from(DIR).join(RECORDS);
        fs.write_sync(
            &rec.join(format!("{}.tmp", record_name(2, &id(2)))),
            b"half",
        )
        .unwrap();
        fs.write_sync(&rec.join("notes"), b"?").unwrap();
        let d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        let r = d.load_records().unwrap();
        assert_eq!(r, vec![(1, id(1), b"v".to_vec())]);
    }

    #[test]
    fn delete_then_reload() {
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        d.write_record(2, &id(2), b"m").unwrap();
        d.write_record(2, &id(2), &[]).unwrap();
        let mut fs = d.into_fs();
        fs.recover();
        let d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        assert!(d.load_records().unwrap().is_empty());
    }

    #[test]
    fn a_torn_history_tail_is_dropped() {
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        d.append_history(b"one").unwrap();
        d.append_history(b"two").unwrap();
        let mut fs = d.into_fs();
        let p = PathBuf::from(DIR).join(HISTORY);
        fs.append_sync(&p, &frame(b"three")[..5]).unwrap();
        let d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        assert_eq!(
            d.load_history().unwrap(),
            vec![b"one".to_vec(), b"two".to_vec()]
        );
    }

    #[test]
    fn an_entry_appended_after_a_torn_tail_survives_the_next_restart() {
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        d.append_history(b"one").unwrap();
        let mut fs = d.into_fs();
        let p = PathBuf::from(DIR).join(HISTORY);
        fs.append_sync(&p, &frame(b"torn")[..5]).unwrap();
        fs.recover();
        let mut d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        d.append_history(b"two").unwrap();
        let mut fs = d.into_fs();
        fs.recover();
        let d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        assert_eq!(
            d.load_history().unwrap(),
            vec![b"one".to_vec(), b"two".to_vec()]
        );
    }

    #[test]
    fn a_failed_append_is_cut_back_before_the_next() {
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        d.append_history(b"one").unwrap();
        for tear in [3, 9, frame(b"lost").len()] {
            d.fs.tear = tear;
            d.fs.fail_next_append = true;
            assert!(d.append_history(b"lost").is_err());
        }
        d.append_history(b"two").unwrap();
        let mut fs = d.into_fs();
        fs.recover();
        let d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        assert_eq!(
            d.load_history().unwrap(),
            vec![b"one".to_vec(), b"two".to_vec()]
        );
    }

    #[test]
    fn history_keeps_the_newest_limit() {
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        for i in 0..(2 * HISTORY_LIMIT + 10) as u32 {
            d.append_history(&i.to_le_bytes()).unwrap();
        }
        let h = d.load_history().unwrap();
        assert_eq!(h.len(), HISTORY_LIMIT);
        let last = (2 * HISTORY_LIMIT + 9) as u32;
        assert_eq!(h.last().unwrap(), &last.to_le_bytes().to_vec());
        let mut fs = d.into_fs();
        fs.recover();
        let d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        assert_eq!(d.load_history().unwrap(), h);
        assert!(
            d.history_len <= 2 * HISTORY_LIMIT,
            "history_len {}",
            d.history_len
        );
    }

    #[test]
    fn radio_four_full_channels_append_without_rewriting() {
        use crate::api::store::{
            compact_radio_entries, encode_radio_commit, HistoryEntry, HistoryKind,
            RadioChannelRecord, RadioCursorRecord,
        };
        use crate::api::types::MessageId;
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        let channels: Vec<RadioChannelRecord> = (1..=4u8)
            .map(|h| RadioChannelRecord {
                hash: h,
                name: format!("c{h}"),
            })
            .collect();
        let cursor = |next: u32| RadioCursorRecord {
            journal_id: 1,
            next_sequence: next,
            list_known: true,
            channels: channels.clone(),
        };
        let entry = |n: u32| HistoryEntry {
            kind: HistoryKind::Message,
            payload: None,
            received: Some(n),
            message: Some(MessageId {
                sender_prefix: vec![1, 2, 3, 4],
                sender_epoch: 1,
                sequence: n,
                digest: vec![0; 8],
            }),
            sender_ts: Some(n),
            text: Some(format!("m{n}")),
            state: None,
            reference: None,
        };
        let compact_at = 4 * HISTORY_LIMIT;
        let mut seq = 1u32;
        for ch in 1..=4u8 {
            for n in 0..HISTORY_LIMIT as u32 {
                let body = encode_radio_commit(&cursor(seq), Some(ch), &[entry(n)]).unwrap();
                d.append_entry_with(&body, compact_at, true, compact_radio_entries)
                    .unwrap();
                seq += 1;
            }
        }
        // The fourth channel filled the log to the compaction point and it
        // was compacted to 4000 entries; the next two events are plain
        // appends, each one write.
        let before = d.fs.step;
        let body = encode_radio_commit(&cursor(seq), Some(1), &[entry(9999)]).unwrap();
        d.append_entry_with(&body, compact_at, true, compact_radio_entries)
            .unwrap();
        assert_eq!(d.fs.step - before, 1, "one append, no rewrite");
        let before = d.fs.step;
        let body = encode_radio_commit(&cursor(seq + 1), Some(2), &[entry(9998)]).unwrap();
        d.append_entry_with(&body, compact_at, true, compact_radio_entries)
            .unwrap();
        assert_eq!(d.fs.step - before, 1, "one append, no rewrite");
        assert_eq!(d.load_log().unwrap().len(), 4 * HISTORY_LIMIT + 2);
    }

    #[test]
    fn a_reopened_stock_log_compacts_at_twice_the_limit() {
        let mut d = ChannelDir::open(MemFs::new(), Path::new(DIR)).unwrap();
        for i in 0..(2 * HISTORY_LIMIT - 1) as u32 {
            d.append_history(&i.to_le_bytes()).unwrap();
        }
        assert_eq!(d.load_log().unwrap().len(), 2 * HISTORY_LIMIT - 1);
        let mut fs = d.into_fs();
        fs.recover();
        let mut d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        // The entry that takes the reopened log to 2 * HISTORY_LIMIT
        // compacts it back to HISTORY_LIMIT.
        d.append_history(&0u32.to_le_bytes()).unwrap();
        assert_eq!(d.load_log().unwrap().len(), HISTORY_LIMIT);
        // Further appends stay within the documented bound.
        for i in 0..(2 * HISTORY_LIMIT) as u32 {
            d.append_history(&i.to_le_bytes()).unwrap();
            assert!(
                d.load_log().unwrap().len() <= 2 * HISTORY_LIMIT,
                "log grew past the documented bound"
            );
        }
        let mut fs = d.into_fs();
        fs.recover();
        let d = ChannelDir::open(fs, Path::new(DIR)).unwrap();
        assert!(d.history_len <= 2 * HISTORY_LIMIT);
    }

    #[test]
    fn the_real_filesystem_round_trips() {
        /// Removes the directory when the test ends, pass or fail.
        struct TempDir(std::path::PathBuf);
        impl Drop for TempDir {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let base = TempDir(std::env::temp_dir().join(format!("mk-durable-{}", std::process::id())));
        let _ = std::fs::remove_dir_all(&base.0);
        let dir = base.0.join("radio").join("channel");
        let mut d = ChannelDir::open(StdFs, &dir).unwrap();
        d.write_record(1, &id(1), b"a").unwrap();
        d.write_record(2, &id(2), b"b").unwrap();
        d.write_record(2, &id(2), &[]).unwrap();
        d.append_history(b"h").unwrap();
        let d = ChannelDir::open(StdFs, &dir).unwrap();
        assert_eq!(d.load_records().unwrap(), vec![(1, id(1), b"a".to_vec())]);
        assert_eq!(d.load_history().unwrap(), vec![b"h".to_vec()]);
    }
}
