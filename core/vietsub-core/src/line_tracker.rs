//! Biến kết quả OCR liên tiếp thành sự kiện câu: câu mới (id mới) hoặc câu biến mất.
//! OCR rung (vài ký tự sai, nền chuyển động sau chữ) không tạo câu mới. Câu mới phải đọc được giống nhau
//! hai lần liên tiếp: chữ hiệu ứng (credit hiện dần từng chữ) đổi mỗi lần đọc nên không thành "câu".

use std::sync::Mutex;

#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum LineEvent {
    /// `first_seen_ms`: lúc đọc thấy câu lần đầu (trước lần đọc xác nhận) — mốc đúng để đo độ trễ.
    New { id: u64, en: String, first_seen_ms: u64 },
    Clear { id: u64 },
}

#[derive(uniffi::Object)]
pub struct LineTracker {
    clear_after_ms: u64,
    st: Mutex<State>,
}

#[derive(Default)]
struct State {
    next_id: u64,
    /// (id, khóa chuẩn hóa) của câu đang hiện
    current: Option<(u64, String)>,
    /// lúc OCR bắt đầu trả rỗng khi đang có câu
    empty_since: Option<u64>,
    /// (khoá, lúc thấy) của câu mới mới đọc được một lần, chờ lần đọc sau xác nhận
    pending: Option<(String, u64)>,
}

/// Giống câu đang hiện quá mức này thì vẫn là câu đó (chịu OCR rung): OCR trên ảnh thu nhỏ đọc lật qua lại
/// "It wasn't" / "liwasn't" (giống 0.897) và tạo câu mới liên tục nếu để 0.9.
const SAME_LINE: f64 = 0.85;
/// Lần đọc thứ hai phải giống lần đầu quá mức này mới xác nhận câu mới — chặt hơn để chữ credit hiện dần
/// ("WUSLY BY AL CRY" / "NUUSLY BY AL CRY", giống 0.875) không lọt.
const CONFIRM: f64 = 0.9;

#[uniffi::export]
impl LineTracker {
    /// `clear_after_ms`: OCR phải rỗng liên tục chừng này mới coi là phụ đề đã tắt (chống nháy).
    #[uniffi::constructor]
    pub fn new(clear_after_ms: u64) -> Self {
        Self { clear_after_ms, st: Mutex::new(State::default()) }
    }

    /// Gọi mỗi lần OCR chạy xong. `ts_ms`: đồng hồ đơn điệu. `trusted`: chữ này đã biết là thật (khớp kho câu)
    /// → phát ngay, không chờ lần đọc xác nhận (chữ rác không bao giờ khớp kho).
    pub fn push_ocr(&self, text: String, ts_ms: u64, trusted: bool) -> Option<LineEvent> {
        let mut st = self.st.lock().unwrap();
        let en = text.split_whitespace().collect::<Vec<_>>().join(" ");
        let key = normalize(&en);
        if key.chars().count() < 2 {
            st.pending = None;
            if st.current.is_some() && st.empty_since.is_none() {
                st.empty_since = Some(ts_ms);
            }
            return st.clear_if_due(ts_ms, self.clear_after_ms);
        }
        st.empty_since = None;
        if let Some((_, cur)) = &st.current {
            if similarity(cur, &key) > SAME_LINE {
                st.pending = None;
                return None;
            }
        }
        let first_seen_ms = match st.pending.take() {
            Some((prev, seen)) if similarity(&prev, &key) > CONFIRM => seen,
            _ if trusted => ts_ms,
            _ => {
                st.pending = Some((key, ts_ms));
                return None;
            }
        };
        st.next_id += 1;
        let id = st.next_id;
        st.current = Some((id, key));
        Some(LineEvent::New { id, en, first_seen_ms })
    }

    /// Có câu đang chờ xác nhận: lần quét sau phải OCR kể cả khi FrameGate báo khung không đổi.
    pub fn is_pending(&self) -> bool {
        self.st.lock().unwrap().pending.is_some()
    }

    /// Gọi mỗi chu kỳ quét kể cả khi khung không đổi, để kịp phát Clear sau khi dải phụ đề trống.
    pub fn tick(&self, ts_ms: u64) -> Option<LineEvent> {
        self.st.lock().unwrap().clear_if_due(ts_ms, self.clear_after_ms)
    }
}

impl State {
    fn clear_if_due(&mut self, now: u64, clear_after_ms: u64) -> Option<LineEvent> {
        let since = self.empty_since?;
        if now.saturating_sub(since) < clear_after_ms {
            return None;
        }
        self.empty_since = None;
        self.current.take().map(|(id, _)| LineEvent::Clear { id })
    }
}

/// Độ giống nhau 0..1 của hai câu sau chuẩn hoá (cùng thước đo LineTracker dùng); bench dùng để chấm điểm.
#[uniffi::export]
pub fn text_similarity(a: String, b: String) -> f64 {
    similarity(&normalize(&a), &normalize(&b))
}

pub(crate) fn normalize(s: &str) -> String {
    s.to_lowercase().chars().filter(|c| c.is_alphanumeric() || *c == ' ').collect::<String>().trim().to_string()
}

/// 1 - levenshtein / độ dài lớn hơn. Câu phụ đề ngắn nên O(n·m) là đủ.
pub(crate) fn similarity(a: &str, b: &str) -> f64 {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    let mut cur = vec![0; b.len() + 1];
    for i in 1..=a.len() {
        cur[0] = i;
        for j in 1..=b.len() {
            cur[j] = (cur[j - 1] + 1).min(prev[j] + 1).min(prev[j - 1] + (a[i - 1] != b[j - 1]) as usize);
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    1.0 - prev[b.len()] as f64 / a.len().max(b.len()) as f64
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Phụ đề thật đứng yên: hai lần đọc liên tiếp giống nhau → lần thứ hai ra sự kiện.
    fn show(t: &LineTracker, text: &str, ts: u64) -> Option<LineEvent> {
        assert_eq!(t.push_ocr(text.into(), ts, false), None, "lần đọc đầu chỉ là ứng viên");
        t.push_ocr(text.into(), ts + 66, false)
    }

    fn new_id(e: Option<LineEvent>) -> u64 {
        match e {
            Some(LineEvent::New { id, .. }) => id,
            other => panic!("expected New, got {other:?}"),
        }
    }

    #[test]
    fn new_line_then_ocr_jitter_is_same_line() {
        let t = LineTracker::new(500);
        assert_eq!(
            show(&t, "  Jason:  We need\nto go. ", 0),
            Some(LineEvent::New { id: 1, en: "Jason: We need to go.".into(), first_seen_ms: 0 })
        );
        assert_eq!(t.push_ocr("Jason: We need t0 go.".into(), 200, false), None);
        assert_eq!(new_id(show(&t, "Lucia: Then drive.", 300)), 2);
    }

    #[test]
    fn clears_only_after_empty_for_grace_period() {
        let t = LineTracker::new(500);
        show(&t, "Hold on tight.", 0);
        assert_eq!(t.push_ocr("".into(), 1000, false), None); // bắt đầu rỗng
        assert_eq!(t.tick(1300), None);
        assert_eq!(t.tick(1500), Some(LineEvent::Clear { id: 1 }));
        assert_eq!(t.tick(9000), None);
    }

    #[test]
    fn long_static_subtitle_is_not_cleared() {
        // P0 Android xoá câu nếu khung đứng yên > 2,5 s; ở đây chỉ OCR rỗng mới dẫn tới Clear.
        let t = LineTracker::new(500);
        show(&t, "A very long line that stays on screen.", 0);
        assert_eq!(t.tick(10_000), None);
    }

    #[test]
    fn flicker_shorter_than_grace_keeps_line() {
        let t = LineTracker::new(500);
        show(&t, "Where's the car?", 0);
        t.push_ocr("".into(), 100, false);
        assert_eq!(t.push_ocr("Where's the car?".into(), 200, false), None);
        assert_eq!(t.tick(2000), None);
    }

    #[test]
    fn text_similarity_ignores_case_and_punctuation() {
        assert_eq!(text_similarity("Hello, World!".into(), "hello world".into()), 1.0);
        assert!(text_similarity("Hold on tight.".into(), "Where's the car?".into()) < 0.5);
    }

    #[test]
    fn same_text_after_clear_is_a_new_line() {
        let t = LineTracker::new(0);
        show(&t, "Yes.", 0);
        assert_eq!(t.push_ocr("".into(), 100, false), Some(LineEvent::Clear { id: 1 }));
        assert_eq!(new_id(show(&t, "Yes.", 200)), 2);
    }

    #[test]
    fn ocr_flip_flop_on_one_line_stays_one_line() {
        // bench x0.5: cùng một câu đọc lật qua lại giữa hai bản
        let t = LineTracker::new(500);
        assert_eq!(new_id(show(&t, "Lucia: It wasn't supposed to be.", 0)), 1);
        for (i, r) in ["Lucia: liwasn't supposed to be.", "Lucia: It wasn't supposed to be."].iter().cycle().take(6).enumerate() {
            assert_eq!(t.push_ocr((*r).into(), 200 + i as u64 * 66, false), None, "{r}");
        }
    }

    #[test]
    fn line_known_from_store_shows_on_first_read() {
        let t = LineTracker::new(500);
        assert_eq!(
            t.push_ocr("Take your shot".into(), 100, true),
            Some(LineEvent::New { id: 1, en: "Take your shot".into(), first_seen_ms: 100 })
        );
        assert_eq!(t.push_ocr("Take your shot".into(), 166, true), None); // vẫn là câu đang hiện
        assert!(!t.is_pending());
        // câu mới chưa có trong kho vẫn cần đọc 2 lần
        assert_eq!(t.push_ocr("Wait your turn".into(), 300, false), None);
        assert_eq!(new_id(t.push_ocr("Wait your turn".into(), 366, false)), 2);
    }

    #[test]
    fn animated_credit_text_never_becomes_a_line() {
        // Ghi lại từ GTA thật: chữ credit hiện dần, mỗi lần OCR một khác → không câu nào được phát.
        let t = LineTracker::new(500);
        let reads = ["NUI SLY BY CR", "WUSLY BY AL CRY", "NUUSLY BY AL CRY", "NUU SLY BY AL", "SLY BY", "VOV DY"];
        for (i, r) in reads.iter().enumerate() {
            assert_eq!(t.push_ocr((*r).into(), i as u64 * 80, false), None, "{r}");
        }
        assert!(t.is_pending());
        t.push_ocr("".into(), 600, false);
        assert!(!t.is_pending());
    }
}
