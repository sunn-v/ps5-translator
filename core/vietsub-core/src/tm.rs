//! T0 kho câu: câu đã dịch lưu SQLite, gặp lại thì hiện ngay không cần dịch.
//! Khớp gần đúng (trigram + Levenshtein) để chịu lỗi OCR như thiếu dấu cách, sai 1–2 ký tự.
//! Bản AI lưu kèm phiên bản hồ sơ game: hồ sơ đổi (thêm nhân vật, sửa xưng hô) thì bản cũ được trả về như
//! bản dịch máy (tier 1) để pipeline gọi AI dịch lại.

use std::collections::HashMap;
use std::sync::Mutex;

use rusqlite::{params, Connection, OptionalExtension};

use crate::line_tracker::{normalize, similarity};

/// Giống nhau tối thiểu để dùng lại bản dịch (cùng ngưỡng LineTracker coi là "cùng một câu").
const FUZZY: f64 = 0.9;
/// Câu ngắn hơn chừng này ký tự chỉ khớp tuyệt đối: "Yes." / "Yep." khác một chữ là khác nghĩa.
const MIN_FUZZY_LEN: usize = 12;
/// Số ứng viên (nhiều trigram chung nhất) đem tính Levenshtein.
const CANDIDATES: usize = 8;

#[derive(Debug, uniffi::Error)]
pub enum TmError {
    Db { message: String },
}

impl std::fmt::Display for TmError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        std::fmt::Debug::fmt(self, f)
    }
}

impl From<rusqlite::Error> for TmError {
    fn from(e: rusqlite::Error) -> Self {
        TmError::Db { message: e.to_string() }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct TmHit {
    pub vi: String,
    /// 1 = dịch máy offline (T1), 2 = AI (T2). Bản tier cao không bị bản tier thấp ghi đè.
    pub tier: u8,
    /// 1.0 = khớp tuyệt đối.
    pub score: f64,
}

#[derive(uniffi::Object)]
pub struct Tm {
    inner: Mutex<Inner>,
}

struct Inner {
    db: Connection,
    keys: Vec<String>,
    trigrams: HashMap<String, Vec<usize>>,
}

#[uniffi::export]
impl Tm {
    /// `path`: file SQLite (mỗi game một file), ":memory:" khi test.
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Self, TmError> {
        let db = Connection::open(path)?;
        db.execute_batch(
            "PRAGMA journal_mode=WAL;
             CREATE TABLE IF NOT EXISTS lines(
                key TEXT PRIMARY KEY, en TEXT NOT NULL, vi TEXT NOT NULL,
                tier INTEGER NOT NULL, updated INTEGER NOT NULL);",
        )?;
        // Kho tạo trước khi có phiên bản hồ sơ: thêm cột; bản AI cũ (version '') sẽ được dịch lại.
        let has_version: bool = db
            .prepare("SELECT 1 FROM pragma_table_info('lines') WHERE name = 'version'")?
            .exists([])?;
        if !has_version {
            db.execute_batch("ALTER TABLE lines ADD COLUMN version TEXT NOT NULL DEFAULT ''")?;
        }
        let keys: Vec<String> = db
            .prepare("SELECT key FROM lines")?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        let mut inner = Inner { db, keys: Vec::new(), trigrams: HashMap::new() };
        for k in keys {
            inner.index(k);
        }
        Ok(Self { inner: Mutex::new(inner) })
    }

    /// `version`: phiên bản hồ sơ hiện tại (`profile_version`); bản AI khác phiên bản trả về tier 1.
    pub fn lookup(&self, en: String, version: String) -> Result<Option<TmHit>, TmError> {
        let key = normalize(&en);
        if key.chars().count() < 2 {
            return Ok(None);
        }
        let inner = self.inner.lock().unwrap();
        if let Some(hit) = inner.get(&key, 1.0, &version)? {
            return Ok(Some(hit));
        }
        if key.chars().count() < MIN_FUZZY_LEN {
            return Ok(None);
        }
        let best = inner
            .candidates(&key)
            .into_iter()
            .map(|i| (similarity(&inner.keys[i], &key), i))
            .filter(|(s, _)| *s >= FUZZY)
            .max_by(|a, b| a.0.total_cmp(&b.0));
        match best {
            Some((score, i)) => inner.get(&inner.keys[i], score, &version),
            None => Ok(None),
        }
    }

    /// Lưu bản dịch; bỏ qua nếu kho đã có bản tier cao hơn cho câu này. `version`: phiên bản hồ sơ lúc dịch.
    pub fn insert(&self, en: String, vi: String, tier: u8, version: String) -> Result<(), TmError> {
        let key = normalize(&en);
        if key.chars().count() < 2 || vi.trim().is_empty() {
            return Ok(());
        }
        let mut inner = self.inner.lock().unwrap();
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs() as i64);
        let added = inner.db.execute(
            "INSERT INTO lines(key, en, vi, tier, updated, version) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(key) DO UPDATE SET en = excluded.en, vi = excluded.vi,
                tier = excluded.tier, updated = excluded.updated, version = excluded.version
             WHERE excluded.tier >= lines.tier",
            params![key, en, vi, tier, now, version],
        )?;
        if added > 0 && !inner.trigrams_contains(&key) {
            inner.index(key);
        }
        Ok(())
    }

    pub fn count(&self) -> u64 {
        self.inner.lock().unwrap().keys.len() as u64
    }
}

impl Inner {
    fn get(&self, key: &str, score: f64, version: &str) -> Result<Option<TmHit>, TmError> {
        Ok(self
            .db
            .query_row("SELECT vi, tier, version FROM lines WHERE key = ?1", [key], |r| {
                let (tier, v): (u8, String) = (r.get(1)?, r.get(2)?);
                let stale = tier >= 2 && v != version; // bản AI theo hồ sơ cũ
                Ok(TmHit { vi: r.get(0)?, tier: if stale { 1 } else { tier }, score })
            })
            .optional()?)
    }

    fn index(&mut self, key: String) {
        let i = self.keys.len();
        for t in trigrams(&key) {
            self.trigrams.entry(t).or_default().push(i);
        }
        self.keys.push(key);
    }

    fn trigrams_contains(&self, key: &str) -> bool {
        // key đã có trong chỉ mục ⇔ trigram đầu tiên của nó trỏ tới đúng key đó
        trigrams(key)
            .next()
            .and_then(|t| self.trigrams.get(&t))
            .is_some_and(|ids| ids.iter().any(|&i| self.keys[i] == key))
    }

    /// Các key chung nhiều trigram nhất với `key`.
    fn candidates(&self, key: &str) -> Vec<usize> {
        let mut counts: HashMap<usize, u32> = HashMap::new();
        for t in trigrams(key) {
            for &i in self.trigrams.get(&t).into_iter().flatten() {
                *counts.entry(i).or_default() += 1;
            }
        }
        let mut ranked: Vec<_> = counts.into_iter().collect();
        ranked.sort_unstable_by(|a, b| b.1.cmp(&a.1));
        ranked.into_iter().take(CANDIDATES).map(|(i, _)| i).collect()
    }
}

fn trigrams(key: &str) -> impl Iterator<Item = String> {
    let chars: Vec<char> = format!(" {key} ").chars().collect();
    (0..chars.len().saturating_sub(2)).map(move |i| chars[i..i + 3].iter().collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    const V: &str = "v1";

    fn tm() -> Tm {
        Tm::open(":memory:".into()).unwrap()
    }

    #[test]
    fn exact_and_ocr_noisy_lookup() {
        let t = tm();
        t.insert("Jason: We need to get out of here.".into(), "Jason: Mình phải ra khỏi đây.".into(), 1, V.into()).unwrap();
        let hit = t.lookup("jason we need to get out of here".into(), V.into()).unwrap().unwrap();
        assert_eq!((hit.tier, hit.score), (1, 1.0));
        // OCR dính chữ "getout" vẫn dùng lại được
        let fuzzy = t.lookup("Jason: We need to getout of here.".into(), V.into()).unwrap().unwrap();
        assert_eq!(fuzzy.vi, "Jason: Mình phải ra khỏi đây.");
        assert!(fuzzy.score < 1.0 && fuzzy.score >= FUZZY);
        assert_eq!(t.lookup("Lucia: Then stop talking and drive.".into(), V.into()).unwrap(), None);
    }

    #[test]
    fn ai_lines_from_an_older_profile_come_back_as_machine_tier() {
        let t = tm();
        t.insert("Take your shot".into(), "Đến lượt mày bắn đấy".into(), 2, "v1".into()).unwrap();
        assert_eq!(t.lookup("Take your shot".into(), "v1".into()).unwrap().unwrap().tier, 2);
        let old = t.lookup("Take your shot".into(), "v2".into()).unwrap().unwrap();
        assert_eq!((old.tier, old.vi.as_str()), (1, "Đến lượt mày bắn đấy")); // vẫn hiện tạm, rồi AI dịch lại
        t.insert("Take your shot".into(), "Đến lượt bạn đánh".into(), 2, "v2".into()).unwrap();
        assert_eq!(t.lookup("Take your shot".into(), "v2".into()).unwrap().unwrap().vi, "Đến lượt bạn đánh");
        // bản máy không có phiên bản: không bao giờ bị coi là cũ
        t.insert("Wait your turn".into(), "Chờ đến lượt".into(), 1, "".into()).unwrap();
        assert_eq!(t.lookup("Wait your turn".into(), "v9".into()).unwrap().unwrap().tier, 1);
    }

    #[test]
    fn upgrades_a_store_created_before_versions() {
        let path = std::env::temp_dir().join(format!("vietsub-tm-old-{}.sqlite", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let db = Connection::open(&path).unwrap();
        db.execute_batch("CREATE TABLE lines(key TEXT PRIMARY KEY, en TEXT NOT NULL, vi TEXT NOT NULL, tier INTEGER NOT NULL, updated INTEGER NOT NULL);
            INSERT INTO lines VALUES ('take your shot', 'Take your shot', 'Đến lượt mày bắn đấy', 2, 0);").unwrap();
        drop(db);
        let t = Tm::open(path.to_string_lossy().to_string()).unwrap();
        assert_eq!(t.lookup("Take your shot".into(), "v1".into()).unwrap().unwrap().tier, 1);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn short_lines_need_exact_match() {
        let t = tm();
        t.insert("Yes.".into(), "Ừ.".into(), 1, V.into()).unwrap();
        assert!(t.lookup("yes".into(), V.into()).unwrap().is_some());
        assert_eq!(t.lookup("Yep.".into(), V.into()).unwrap(), None);
    }

    #[test]
    fn higher_tier_wins() {
        let t = tm();
        t.insert("Hold on tight.".into(), "Giữ chặt.".into(), 2, V.into()).unwrap();
        t.insert("Hold on tight.".into(), "Giữ chặt vào.".into(), 1, V.into()).unwrap(); // T1 không đè T2
        assert_eq!(t.lookup("Hold on tight.".into(), V.into()).unwrap().unwrap().vi, "Giữ chặt.");
        t.insert("Hold on tight.".into(), "Bám chắc vào!".into(), 2, V.into()).unwrap();
        assert_eq!(t.lookup("Hold on tight.".into(), V.into()).unwrap().unwrap().vi, "Bám chắc vào!");
        assert_eq!(t.count(), 1);
    }

    /// Mục tiêu M4: câu lặp lại hiện < 50 ms sau OCR. `cargo test --release -- --ignored` để đo.
    #[test]
    #[ignore]
    fn fuzzy_lookup_under_50ms_with_20k_lines() {
        let t = tm();
        let words = ["the", "car", "we", "need", "to", "go", "police", "money", "where", "is", "my", "brother", "now", "run"];
        for i in 0..20_000usize {
            let line: Vec<&str> = (0..8).map(|j| words[(i * 7 + j * 13 + i / 14) % words.len()]).collect();
            t.insert(format!("{} {i}", line.join(" ")), format!("vi {i}"), 1, V.into()).unwrap();
        }
        let start = std::time::Instant::now();
        let hit = t.lookup("the car we need togo police money where 12345".into(), V.into()).unwrap();
        let ms = start.elapsed().as_secs_f64() * 1000.0;
        println!("fuzzy lookup over {} lines: {ms:.2} ms, hit = {hit:?}", t.count());
        assert!(ms < 50.0);
    }

    #[test]
    fn persists_and_reindexes_on_open() {
        let path = std::env::temp_dir().join(format!("vietsub-tm-{}.sqlite", std::process::id()));
        let p = path.to_string_lossy().to_string();
        Tm::open(p.clone()).unwrap().insert("Find us somewhere quiet to lay low.".into(), "Tìm chỗ nào yên tĩnh để ẩn mình.".into(), 1, V.into()).unwrap();
        let reopened = Tm::open(p).unwrap();
        assert!(reopened.lookup("Find us somewhere quiet to lay low".into(), V.into()).unwrap().is_some());
        assert!(reopened.lookup("Find us somewhere quiet tolay low.".into(), V.into()).unwrap().is_some()); // qua chỉ mục trigram
        let _ = std::fs::remove_file(path);
    }
}
