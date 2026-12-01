# ps5vietsub

Dịch phụ đề game PS5 sang tiếng Việt theo thời gian thực, dựa trên lõi Remote Play của
[chiaki-ng](https://github.com/streetpea/chiaki-ng) (AGPL-3.0, nên repo này cũng theo AGPL-3.0).

Repo giữ fork ở dạng **patch mỏng** (`patches/`) áp lên một commit chiaki-ng cố định,
để dễ rebase khi upstream cập nhật theo firmware PS5.

## Build bản macOS (đang làm, xem `docs/PLAN-macos.md`)

Cần: Xcode 26+, Rust (`rustup`), `brew install cmake protobuf xcodegen openssl@3 opus json-c libevent`.

```bash
./scripts/build-mac.sh --fast      # setup chiaki-ng → ChiakiLib + VietSubCore xcframework → build/VietSub.app (ký ad-hoc)
./scripts/build-mac.sh             # bản phát: Developer ID + notarize + .dmg
open apple/VietSubMac.xcodeproj    # sau khi chạy script trên một lần
```

Test: `cd core && cargo test` (Rust) · `cd apple/VietSubKit && swift test` (gọi qua FFI).

| Thư mục | Vai trò |
|---|---|
| `native/build-chiaki-apple.sh` | chiaki-ng `lib/` + mọi phụ thuộc → 1 `.a` tĩnh → `ChiakiLib.xcframework` |
| `core/` | Rust `vietsub-core` (FrameGate, LineTracker) + uniffi → Swift |
| `apple/VietSubKit` | Swift package dùng chung Mac/iOS |
| `apple/project.yml` | XcodeGen cho app `VietSubMac` (không commit `.xcodeproj`) |

**Chơi thử (M1):** mở `build/VietSub.app` → PS5 hiện trong danh sách → **Ghép máy…** (đăng nhập PSN,
rồi nhập mã 8 số ở PS5: Cài đặt → Hệ thống → Remote Play → Liên kết thiết bị) → **Đánh thức** nếu PS5 đang nghỉ → **Chơi**.
Log của chiaki: Console.app, lọc subsystem `cafe.getapps.vietsub`. Có tiếng và nhận tay cầm (DualSense/Xbox nối Bluetooth hoặc USB với Mac).

**Phụ đề (M3):** trong cửa sổ stream bấm **Vùng phụ đề** để kéo khung trùm dòng phụ đề của game; bản dịch hiện đè lên đó.
Lần đầu macOS hỏi tải gói dịch Anh→Việt. Cỡ chữ/nền/vị trí: VietSub → Cài đặt (⌘,). Metrics: `~/Library/Logs/VietSub/`.
Thử không cần PS5: nút **Mở video thử…** ở cửa sổ chính, chọn video quay sẵn.

**Dịch màn hình (điện thoại, tin nhắn, menu):** trong cửa sổ stream bấm **⌘T** (hoặc nút "Dịch màn hình"). App đọc toàn khung,
gom chữ thành khối, khối nào đứng yên thì dịch (AI: cả màn hình một lần gọi; không AI: Apple) và vẽ đè đúng chỗ. ⌘T lần nữa để tắt.

**Dịch AI (M4):** Cài đặt → Dịch AI: bật, chọn **Claude** hoặc **Gemini**, chọn model, dán API key của bên đó (lưu Keychain). Bật AI thì chỉ hiện bản AI (không hiện bản Apple trước);
AI lỗi hoặc chưa có key thì câu đó tự dùng bản Apple Translation; mọi bản dịch vào kho câu `~/Library/Application Support/VietSub/tm-gta6.sqlite`, câu lặp lại hiện tức thì.
Hồ sơ game (`profiles/gta6.yaml`): nhân vật (`characters`: giới tính, là ai), xưng hô từng cặp (`relations`), tên riêng,
tiếng lóng. Sửa trong app: Cài đặt → Nhân vật → **Mở hồ sơ game** (bản sửa ở `~/Library/Application Support/VietSub/profiles/`),
đóng/mở lại cửa sổ stream là áp dụng. App liệt kê nhãn người nói mới gặp chưa khai báo; bản AI cũ trong kho tự dịch lại khi hồ sơ đổi.
Xem prompt thật: `cargo test --manifest-path core/Cargo.toml -p vietsub-core print_gta6_prompt -- --ignored --nocapture`.

**Phụ đề lên TV (M5):** PS5 nối HDMI vào TV như thường, Mac stream bằng VietSub để đọc phụ đề, app **VietSub TV**
(thư mục `tv/`, Android TV/Google TV) vẽ bản dịch đè lên hình HDMI. Bật **Chế độ TV** trong cửa sổ stream (Mac tắt tiếng,
không gửi tay cầm của Mac — bạn chơi bằng tay cầm nối PS5). TV tự tìm Mac trong LAN (Bonjour `_vietsub._tcp`).

```bash
./tv/install-tv.sh <IP-TV>     # build APK, cài qua adb, cấp quyền vẽ đè, mở app (xem chuẩn bị ở đầu script)
```

**Bench OCR** (không cần PS5, cần `brew install ffmpeg-full` để tạo video mẫu):

```bash
./tools/bench/make-sample.sh
swift run -c release --package-path tools/bench bench build/bench/sample.mp4 --srt tools/bench/sample.srt
```

## Build bản thử nghiệm P0 (Android: điện thoại S23 và TV Sony) — tạm dừng

Cần: Android Studio (có NDK 28.2.13676358 + CMake), Python 3 có `protobuf`
(`pip3 install protobuf` — nanopb cần để sinh code).

```bash
./scripts/setup.sh
# Mở chiaki-ng/android trong Android Studio → Run trên S23 hoặc TV
# hoặc dòng lệnh:
cd chiaki-ng/android && ./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

App tên **VietSub P0** (package `com.metallic.chiaki.vietsub`), cài song song được với Chiaki gốc.

Xem `docs/P0-test.md` để biết cách test và đo độ trễ.
