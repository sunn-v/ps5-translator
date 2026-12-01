//! Logic dịch phụ đề dùng chung cho Mac/iOS/Android (gọi qua uniffi).

uniffi::setup_scaffolding!();

pub mod frame_gate;
pub mod line_tracker;
pub mod profile;
pub mod tm;

/// Phiên bản crate, để app kiểm tra đã link đúng core.
#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}
