//! Báo "vùng phụ đề đã đổi" từ mặt luma, để chỉ chạy OCR khi cần.
//! Chữ ký = ảnh thu nhỏ 64×16 (trung bình ô); đổi khi trung bình |Δ| giữa hai chữ ký vượt ngưỡng,
//! hoặc một ô đổi mạnh (câu ngắn chỉ phủ một góc ROI, trung bình toàn vùng không đủ lớn).

use std::sync::Mutex;

const SIG_W: usize = 64;
const SIG_H: usize = 16;
/// |Δ| một ô (trung bình ~24×15 px ở 1080p) coi là có chữ đổi; nhiễu nén trên nền đứng yên chỉ ~1–2.
const CELL_THRESHOLD: u16 = 24;

#[derive(Debug, PartialEq, uniffi::Error)]
pub enum FrameError {
    BufferTooSmall { len: u64, need: u64 },
    BadSize { width: u32, height: u32, stride: u32 },
}

impl std::fmt::Display for FrameError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        std::fmt::Debug::fmt(self, f)
    }
}

#[derive(uniffi::Object)]
pub struct FrameGate {
    threshold: f64,
    last: Mutex<Option<Vec<u16>>>,
}

#[uniffi::export]
impl FrameGate {
    /// `threshold`: trung bình |Δ luma| (0..255) coi là đổi; P0 Android dùng 4.0.
    #[uniffi::constructor]
    pub fn new(threshold: f64) -> Self {
        Self { threshold, last: Mutex::new(None) }
    }

    /// `luma`: vùng ROI của mặt Y, hàng thứ r bắt đầu ở `r * stride` (không cần copy lại cho khít).
    /// Trả true nếu khung đầu tiên hoặc vùng phụ đề đã đổi.
    pub fn push(&self, luma: Vec<u8>, width: u32, height: u32, stride: u32) -> Result<bool, FrameError> {
        let sig = signature(&luma, width as usize, height as usize, stride as usize)?;
        let mut last = self.last.lock().unwrap();
        let changed = match last.as_ref() {
            None => true,
            Some(prev) => mean_abs_diff(prev, &sig) > self.threshold || max_abs_diff(prev, &sig) > CELL_THRESHOLD,
        };
        *last = Some(sig);
        Ok(changed)
    }

    /// Quên khung trước (đổi ROI, kết nối lại): lần push sau chắc chắn báo đổi.
    pub fn reset(&self) {
        *self.last.lock().unwrap() = None;
    }
}

fn signature(luma: &[u8], w: usize, h: usize, stride: usize) -> Result<Vec<u16>, FrameError> {
    if w < SIG_W || h < SIG_H || stride < w {
        return Err(FrameError::BadSize { width: w as u32, height: h as u32, stride: stride as u32 });
    }
    let need = (h - 1) * stride + w;
    if luma.len() < need {
        return Err(FrameError::BufferTooSmall { len: luma.len() as u64, need: need as u64 });
    }
    let mut sig = Vec::with_capacity(SIG_W * SIG_H);
    for cy in 0..SIG_H {
        let (y0, y1) = (cy * h / SIG_H, (cy + 1) * h / SIG_H);
        for cx in 0..SIG_W {
            let (x0, x1) = (cx * w / SIG_W, (cx + 1) * w / SIG_W);
            let mut sum = 0u64;
            for y in y0..y1 {
                let row = &luma[y * stride + x0..y * stride + x1];
                sum += row.iter().map(|&v| v as u64).sum::<u64>();
            }
            sig.push((sum / ((y1 - y0) * (x1 - x0)) as u64) as u16);
        }
    }
    Ok(sig)
}

fn mean_abs_diff(a: &[u16], b: &[u16]) -> f64 {
    let s: u64 = a.iter().zip(b).map(|(&x, &y)| (x as i32 - y as i32).unsigned_abs() as u64).sum();
    s as f64 / a.len() as f64
}

fn max_abs_diff(a: &[u16], b: &[u16]) -> u16 {
    a.iter().zip(b).map(|(&x, &y)| x.abs_diff(y)).max().unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(w: usize, h: usize, stride: usize, f: impl Fn(usize, usize) -> u8) -> Vec<u8> {
        let mut v = vec![0xEE; stride * h]; // phần đệm cuối hàng mang giá trị rác, không được tính
        for y in 0..h {
            for x in 0..w {
                v[y * stride + x] = f(x, y);
            }
        }
        v
    }

    #[test]
    fn first_frame_changed_then_stable() {
        let g = FrameGate::new(4.0);
        let f = frame(640, 120, 704, |x, _| (x % 200) as u8);
        assert!(g.push(f.clone(), 640, 120, 704).unwrap());
        assert!(!g.push(f.clone(), 640, 120, 704).unwrap());
    }

    #[test]
    fn small_noise_ignored_text_change_detected() {
        let g = FrameGate::new(4.0);
        let base = frame(640, 120, 640, |_, _| 30);
        g.push(base, 640, 120, 640).unwrap();
        let noisy = frame(640, 120, 640, |x, y| 30 + ((x + y) % 3) as u8);
        assert!(!g.push(noisy, 640, 120, 640).unwrap());
        // dòng chữ trắng ở giữa dải
        let text = frame(640, 120, 640, |x, y| if (40..80).contains(&y) && (100..540).contains(&x) && x % 6 < 3 { 235 } else { 30 });
        assert!(g.push(text, 640, 120, 640).unwrap());
    }

    #[test]
    fn short_line_in_corner_is_a_change() {
        let g = FrameGate::new(4.0);
        g.push(frame(640, 120, 640, |_, _| 30), 640, 120, 640).unwrap();
        // "Ok." nhỏ: 30×20 px chữ trắng — trung bình toàn ROI < 4 nhưng vài ô đổi mạnh
        let small = frame(640, 120, 640, |x, y| if (300..330).contains(&x) && (50..70).contains(&y) { 235 } else { 30 });
        assert!(g.push(small, 640, 120, 640).unwrap());
    }

    #[test]
    fn rejects_short_buffer_and_tiny_frames() {
        let g = FrameGate::new(4.0);
        assert!(matches!(g.push(vec![0u8; 100], 640, 120, 640), Err(FrameError::BufferTooSmall { .. })));
        assert!(matches!(g.push(vec![0u8; 100], 10, 10, 10), Err(FrameError::BadSize { .. })));
        // hàng cuối không cần đủ stride
        assert!(g.push(vec![0u8; 119 * 700 + 640], 640, 120, 700).is_ok());
    }
}
