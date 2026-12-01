# Kế hoạch bản macOS (làm trước, rồi port iOS/Android)

Máy dev: MacBook Pro M1 Pro. Mục tiêu: app Mac vừa **chơi PS5 qua Remote Play có phụ đề Việt**,
vừa làm **"máy dịch" cho TV Sony** (chế độ người xem) — cùng một pipeline.

---

## 1. Quyết định kiến trúc

| Lớp | Công nghệ | Port sang |
|---|---|---|
| Remote Play | **chiaki-ng `lib/` (C)**, build static → `ChiakiLib.xcframework` | iOS: cùng lib · Android: đã có trong chiaki-ng |
| Logic dịch dùng chung | **Rust crate `vietsub-core`** + uniffi → Swift / Kotlin | Dùng nguyên |
| Lớp nền tảng Apple | **Swift package `VietSubKit`**: VideoToolbox, Vision, Translation, FoundationModels, GameController, AVAudioEngine | iOS dùng lại ~80% |
| UI | SwiftUI + AppKit (NSView cho video) | iOS: SwiftUI + UIKit |

Lý do không fork GUI Qt của chiaki-ng: code Swift + framework Apple chạy được gần nguyên trên iOS;
Android chỉ cần thay lớp nền tảng (MediaCodec, ML Kit), còn lõi C + Rust giữ nguyên.
Tham khảo có sẵn: `m4p/chiakiapp` (app Mac native dùng lib chiaki + giải mã phần cứng).

### Hai chế độ chạy
- **Chơi trên Mac**: hiện video + phụ đề, nhận tay cầm/bàn phím, có âm thanh.
- **Người xem (cho TV)**: kết nối bằng tài khoản PSN phụ, không gửi input, có thể ẩn video,
  xin luồng 720p30; chỉ OCR + dịch rồi đẩy phụ đề sang app Android TV (vẽ đè HDMI).

---

## 2. Cấu trúc repo

```
ps5vietsub/
├─ third_party/chiaki-ng/        submodule, commit cố định + patches/
├─ native/
│  └─ build-chiaki-apple.sh      CMake → libchiaki.a (arm64 macOS; sau: iOS) → ChiakiLib.xcframework
├─ core/                         Rust workspace
│  ├─ vietsub-core/              frame_gate, line_tracker, tm, translator, profiles, tvlink, metrics
│  └─ uniffi-bindgen/            sinh VietSubCore.swift / .kt
├─ apple/
│  ├─ project.yml                XcodeGen (không commit .xcodeproj)
│  ├─ VietSubKit/                Swift package: Session, Video, Audio, Input, OCR, Translate, LLM, Overlay
│  └─ VietSubMac/                app target (UI, settings, onboarding)
├─ tv/                           app Android TV nhận phụ đề (Kotlin) — giai đoạn M5
├─ profiles/gta6.yaml            tên riêng, tiếng lóng, xưng hô, vùng phụ đề mặc định
├─ tools/bench/                  chạy pipeline trên video quay sẵn (không cần PS5)
├─ android/                      bản P0 Android (patch hiện có) — tạm dừng
└─ docs/
```

---

## 3. Pipeline chi tiết trên Mac

```
chiaki video cb (Annex-B H.264/HEVC)
  → tách VPS/SPS/PPS → CMVideoFormatDescription → AVCC → CMSampleBuffer
  → VTDecompressionSession (RealTime, async) → CVPixelBuffer NV12 (IOSurface)
      ├─→ hiển thị: AVSampleBufferDisplayLayer (DisplayImmediately)   [Metal nếu cần trễ thấp hơn]
      └─→ 15 Hz: lấy mặt Y (luma) trong ROI → chữ ký 64×16 → vietsub-core.frame_gate
              đổi? → Vision VNRecognizeTextRequest(regionOfInterest, en-US) trên chính CVPixelBuffer (zero-copy)
              → core.line_tracker (gộp câu trùng, phát hiện câu mới/câu biến mất)
              → core.translator:
                   T0  kho câu (SQLite, so khớp gần đúng)                ~1 ms
                   T1  Apple Translation (offline)                       ~50–150 ms  → hiện ngay
                   T2  LLM: FoundationModels (offline) hoặc cloud streaming → thay chữ khi về
              → overlay SwiftUI  +  tvlink → TV  +  TTS (AVSpeechSynthesizer vi-VN, tùy chọn)
```

**Ghi chú kỹ thuật**
- Xin luồng **SDR** (tắt HDR) để màu phụ đề ổn định cho OCR; 1080p60 khi chơi, 720p30 ở chế độ người xem.
- Vision chạy được trực tiếp trên CVPixelBuffer + `regionOfInterest` → không copy ảnh. So sánh `.fast` vs `.accurate` bằng bench.
- `TranslationSession(installedSource:target:)` dùng trực tiếp không cần UI trên **macOS 26+**;
  lần đầu phải tải gói EN→VI qua `prepareTranslation()`. macOS thấp hơn: giữ session qua view SwiftUI ẩn `.translationTask`.
- FoundationModels: hỗ trợ tiếng Việt, nhưng yêu cầu ngôn ngữ máy + Siri là ngôn ngữ được hỗ trợ. Chất lượng dịch phải đo, không mặc định tin.
- Cloud LLM: streaming SSE, tắt thinking, giữ kết nối HTTP/2 mở sẵn, prompt cố định cache được.
  Giai đoạn dev dùng key cá nhân trong Keychain; khi phát hành đi qua proxy server.
- Âm thanh: `chiaki_opus_decoder` → PCM → `AVAudioSourceNode` với ring buffer ~40 ms.
- Input: GameController (DualSense: nút, cần, cò, touchpad, gyro) → `ChiakiControllerState`;
  bàn phím/chuột lấy từ dự án chuột-phím ở giai đoạn sau.
- Lưu regist key, token PSN trong **Keychain**. App Sandbox + `NSLocalNetworkUsageDescription` + Bonjour.

### vietsub-core (Rust) — API cho Swift/Kotlin
```
FrameGate.push(luma: bytes, w, h, ts) -> GateResult { changed, empty }
LineTracker.push_ocr(text, boxes, ts) -> Option<LineEvent { id, en, kind: New|Clear }>
Translator.translate(line_id, en, ctx) -> stream of TranslationUpdate { id, vi, tier }
   PlatformMt (callback interface: Apple Translation / ML Kit)
   PlatformLlm (callback interface: FoundationModels) | CloudLlm (reqwest, SSE)
Tm.lookup / insert / next_line_hint
TvLink.start_server / pair(code) / send(update)
Metrics.span(line_id, stage, ts) → CSV/JSON
```

---

## 4. Giai đoạn (≈ 6–7 tuần)

### M0 – Toolchain (2–3 ngày)
- [x] `native/build-chiaki-apple.sh`: build `libchiaki.a` arm64 (Release, tắt GUI/CLI/tests; OpenSSL, json-c,
      miniupnpc, curl, opus theo external-project hoặc Homebrew) → `ChiakiLib.xcframework` + module map.
- [x] `core/`: crate + uniffi → `VietSubCoreFFI.xcframework` (arm64) + `vietsub_core.swift` (`core/build-apple.sh`).
- [x] XcodeGen `project.yml`, app trống gọi `chiaki_rp_version_string()` và `coreVersion()`.
- [x] Script build/sign/notarize theo kiểu `build-mac.sh` sẵn có (`scripts/build-mac.sh`; phần notarize chưa chạy thử).
- **Xong khi:** app mở được, in ra phiên bản chiaki + core. ✅ `chiaki RP 1.0 · vietsub-core 0.1.0`

**Ghi chú M0 (thực tế khác plan):**
- chiaki-ng vẫn ở `chiaki-ng/` (clone bởi `scripts/setup.sh`, commit cố định) chứ chưa là submodule `third_party/` — repo chưa có git.
- Mọi phụ thuộc (OpenSSL 3, opus, json-c, libevent, curl, miniupnpc, nanopb, jerasure) gộp vào một `.a`;
  app không phụ thuộc dylib Homebrew. Vì dùng `.a` Homebrew nên deployment target = macOS của máy build (15.0).
- Máy dev đang ở **macOS 15.6**: `TranslationSession(installedSource:target:)` (macOS 26) và FoundationModels (macOS 26)
  **không chạy được trên máy này** → T1 phải dùng đường view SwiftUI ẩn `.translationTask`; T2 FoundationModels chỉ test được sau khi lên macOS 26.

### M1 – Kết nối & video (1 tuần)
- [x] Discovery LAN (`chiaki_discovery_service`, broadcast từng card mạng), danh sách PS5, trạng thái ngủ/thức, đánh thức. Đã thấy PS5 thật trên LAN.
- [x] Đăng nhập PSN trong **WKWebView** (không lưu cookie), tự bắt URL redirect → account ID. Trang đăng nhập đã tải được; chưa đăng nhập thử.
- [x] Đăng ký bằng PIN (`chiaki_regist_*`), lưu Keychain (`HostStore`). Chưa chạy thử với PS5.
- [x] `RemotePlaySession` (Swift bọc `chiaki_session_*`, callback qua `Unmanaged`). Chưa chạy thử với PS5.
- [x] Bộ giải mã VideoToolbox H.264 + HEVC (test bằng video mẫu), giải mã lỗi → `chiaki_session_request_idr`.
- [x] Hiển thị AVSampleBufferDisplayLayer, giữ tỉ lệ; toàn màn hình bằng nút xanh của cửa sổ.
- Chưa làm: ô nhập passcode đăng nhập PS5 (hiện báo lỗi bảo tắt passcode), chọn chất lượng trong UI (mặc định 1080p60 HEVC).
- **Xong khi:** stream 1080p60 ổn định 30 phút; đo độ trễ so với TV (quay cả hai màn hình bằng điện thoại 240 fps).
- **Đã thử với PS5 thật (30/11):** ghép máy bằng Account ID dán vào + PIN ✅, stream HEVC hiện màn hình chính PS5 ✅,
  RTT ~2 ms, sau IDR đầu không mất khung, âm thanh Opus 2ch/48 kHz khởi tạo ✅. Chưa: chạy 30 phút, đo độ trễ so với TV.

### M2 – Chơi được (3–4 ngày)
- [x] Âm thanh Opus → `AVAudioSourceNode`, ring buffer đệm 40 ms (đệm lại khi hụt, bỏ mẫu cũ khi dồn > 80 ms). Có test; chưa nghe thử với PS5.
- [x] DualSense/Xbox pad qua GameController (tay cầm "current"); nút, cần, cò, nút touchpad + vị trí ngón; nút PS/Create không để macOS chiếm.
- Chưa làm: gyro/accel, rung/haptics/cò thích ứng (GTA không cần), bàn phím/chuột (lấy từ dự án chuột-phím).
- **Xong khi:** chơi GTA 6 trên Mac 30 phút không rớt kết nối, không lệch tiếng.

### M3 – Phụ đề v1 (1 tuần)
- [x] Chọn vùng phụ đề: nút "Vùng phụ đề" trên cửa sổ stream, kéo khung/đổi cỡ trên hình đang chạy (không cần dừng hình), lưu UserDefaults.
      Chưa có: hồ sơ theo game + `gta6.yaml` (dời sang M4 cùng tên riêng/tiếng lóng); mặc định là dải GTA 10–90% × 74–97%.
- [x] FrameGate + LineTracker trong Rust (có test; Clear chỉ khi OCR rỗng liên tục ≥ `clear_after_ms`,
      sửa lỗi P0 xoá câu khi khung đứng yên > 2,5 s). `FrameGate.push` nhận ROI luma kèm `stride` nên không cần chép lại cho khít.
- [x] Vision OCR với ROI, `.accurate`, tắt sửa lỗi ngôn ngữ (bench: nhanh hơn 28 ms, chữ đúng gần bằng). Chỉ giữ dòng căn giữa + phần lớn là chữ cái
      (bỏ chữ rác từ nền/HUD). FrameGate thêm ngưỡng theo ô để câu ngắn không bị nhận muộn.
- [x] T1 Apple Translation qua `.translationTask` (macOS 15), overlay đè đúng chỗ phụ đề gốc; cỡ chữ/nền/vị trí ở Cài đặt (⌘,).
      Chưa chạy thật: lần đầu macOS hỏi tải gói Anh→Việt.
- [x] Metrics CSV mỗi câu (`~/Library/Logs/VietSub/metrics-*.csv`): ocr_ms, translate_ms, total_ms (khung được quét → bản dịch sẵn sàng). Viết bằng Swift, không qua Rust.
- [x] `tools/bench`: AVAssetReader → đúng `SubtitleScanner` của app → chấm theo `.srt` (tỉ lệ bắt câu, độ trễ, câu sót/thừa). `make-sample.sh` tạo video mẫu.
      Bench chỉ đo phần OCR (CLI không có TranslationSession trên macOS 15); app có "Mở video thử…" để chạy cả dịch + overlay trên video.
      Video mẫu tổng hợp 97 s / 24 câu: **24/24 câu, 0 câu thừa, khung có chữ → nhận ra câu p50 147 ms, p95 185 ms** (OCR p50 94 ms).
      Còn thiếu so với tiêu chí: mẫu 15 phút quay từ game thật, và đo cả T1 (mục tiêu tổng p50 < 200 ms có thể vượt vì OCR ~94 ms + T1 50–150 ms).
- **Xong khi:** trên mẫu 15 phút: ≥ 95% câu được bắt; p50 từ lúc frame có chữ → hiện bản dịch < 200 ms.
- **Tăng tốc (01/12):** quét 30 Hz; câu khớp kho câu phát ngay ở lần đọc đầu (bỏ đọc xác nhận — rác không khớp kho); OCR trên vùng
  phụ đề cắt + thu nhỏ 0,5 (Core Image) → bench OCR p50 129→69 ms, frame có chữ → nhận ra câu 191→134 ms, vẫn 24/24, chữ đúng ngang.
  LineTracker tách ngưỡng: giống câu đang hiện 0,85 (chịu OCR rung), xác nhận câu mới 0,9 (chặn chữ credit).
  Câu lặp lại (kho câu) ước ~50–90 ms; câu mới + AI không thể < 100 ms (riêng mạng + token đầu ~400–500 ms) → cần kho câu dùng chung (P3).
- **Thử với GTA thật qua stream (01/12, 44 câu):** OCR 52–111 ms, Apple Translation 43–68 ms, tổng (khung được quét → bản dịch) 102–168 ms;
  kho câu T0 trúng: 0,1 ms tra, tổng 76–104 ms. Lộ ra: (1) chữ credit hiện dần sinh 8 "câu" rác/0,9 s → giờ câu mới phải đọc giống nhau
  2 lần liên tiếp (lần 2 quét ngay khung kế, bench p50 147→207 ms); (2) nhãn nút/menu viết hoa ("CLOSE", "MOVE") và chữ Kirin rác →
  lọc chữ Latin + bỏ dòng toàn chữ hoa (cờ `ignore_all_caps` trong hồ sơ GTA); (3) OCR sai chữ đầu ("wnough", "uoes") → bật lại
  sửa lỗi ngôn ngữ của Vision + `customWords` = tên riêng trong hồ sơ. Bench tổng hợp không lộ ra (3) nên lần trước tắt nhầm.
- **Sau khi sửa (01/12, 18 câu thoại Jason–Lucia):** 0 dòng rác, chữ OCR đúng gần tuyệt đối kể cả tên người nói; khung xác nhận → bản
  dịch T1 92–175 ms (p50 ~136 ms). Cộng lần đọc đầu (~70–100 ms) thì frame có chữ → bản dịch ước ~210–240 ms, vượt nhẹ mục tiêu 200 ms;
  metrics từ bản này tính từ lần đọc đầu (`first_seen_ms`). Chất lượng T1 (Apple) là điểm yếu: dịch sai thành ngữ ("hit me" → "đánh tôi",
  "wedding band" → "ban nhạc"), xưng "bạn/tôi" thay vì "anh/em" giữa Jason–Lucia → cần T2 với ngữ cảnh + quy tắc xưng hô.

### M4 – Dịch AI + kho câu (1 tuần)
- [x] `profiles/gta6.yaml`: ROI + kiểu căn, tên riêng, glossary tiếng lóng, quy tắc xưng hô, văn phong. Rust `parse_profile` (kiểm ROI hợp lệ),
      `llm_system_prompt` / `llm_user_prompt` dùng chung Mac/Android. App đóng gói file vào Resources.
- [x] T2 cloud: Claude Messages API qua HTTP thô (Swift chưa có SDK chính thức), stream SSE, `effort: low`, server-side fallback khi bị từ chối,
      6 câu trước làm ngữ cảnh, bản AI về thì thay bản T1 tại chỗ. Bật + chọn model + lưu API key (Keychain) ở Cài đặt. Mặc định `claude-opus-5-5`.
      Thêm Gemini (Interactions API `/v1beta/interactions?alt=sse`, `gemini-3.5-flash-lite` thinking `minimal` / `gemini-3.8-flash`), chọn bên ở Cài đặt.
      Chưa gọi thật (máy chưa có key). FoundationModels: chưa làm — cần macOS 26, máy dev đang 15.6.
- [x] Kho câu (Rust + SQLite bundled, mỗi game một file ở Application Support): khoá chuẩn hoá, khớp gần đúng trigram + Levenshtein ≥ 0,9
      (câu < 12 ký tự chỉ khớp tuyệt đối), bản AI không bị bản máy ghi đè. Tra 20k câu: 8,5 ms.
      Chưa làm: cạnh "câu kế tiếp" (chỉ có ích khi có kho chung trên server, P3).
- [x] Hồ sơ v2: `characters` (giới tính/nhóm, mô tả) + `relations` (xưng hô từng cặp, kiểm tra tên khai báo) vào prompt;
      `profile_version` (băm prompt) gắn vào bản AI trong kho → hồ sơ đổi thì bản cũ trả về tier 1 và được AI dịch lại;
      `speaker_label` + danh sách "nhân vật mới gặp" trong Cài đặt (chép mẫu YAML); hồ sơ người dùng sửa được, đọc lại mỗi lần mở stream.
- [ ] So sánh chất lượng mù 100 câu: cần câu thật từ game (metrics CSV ghi sẵn en + vi theo từng tầng `source`).
- **Xong khi:** bản AI p50 < 800 ms (token đầu); câu lặp lại hiện trong < 50 ms sau OCR.
- **Thử với GTA thật (01/12, Gemini `gemini-3.5-flash-lite`, 20 câu AI):** token đầu p50 ~520 ms ✅ (câu đầu 1,56 s do mở kết nối),
  cả câu p50 ~840 ms; kho câu tra 0,1 ms ✅ (tổng từ lần đọc đầu 107–214 ms); T1 từ lần đọc đầu p50 ~230 ms.
  Chất lượng AI hơn hẳn Apple ("Take your shot": "Chụp ảnh của bạn" → "Đến lượt em bắn đi"; xưng anh/em, tao/mày đúng vai).
  Lỗi: chữ hướng dẫn không có người nói bị dịch theo giọng nhân vật ("Đến lượt mày bắn") rồi kẹt trong kho → prompt thêm quy tắc
  dịch trung tính cho dòng không có nhãn người nói. Còn: chữ hướng dẫn có biểu tượng nút bị OCR cắt mảnh (") to aim…", "to shoot Use");
  chưa so Claude (chưa có key Anthropic).

### M4b – Dịch màn hình: điện thoại, tin nhắn, menu (01/12)
- [x] ⌘T bật/tắt; `ScreenScanner` OCR toàn khung 2,5 lần/giây (accurate, không thu nhỏ), gom dòng sát nhau thành khối,
      chỉ dịch khối đọc giống nhau 2 lần quét liên tiếp (ổn định theo chữ, nền game sau điện thoại vẫn chạy), bỏ dòng phụ đề.
- [x] Dịch: kho câu → AI cả màn hình một lần gọi (`llm_screen_system_prompt`, kết quả "1. …" đọc bằng `parse_numbered_lines`)
      → thiếu/lỗi thì Apple; vẽ đè từng khối, chữ tự co.
- [ ] Chưa thử với điện thoại/menu GTA thật.

### M5 – Chế độ người xem + TV Sony (1 tuần)
- [x] "Chế độ TV" trong cửa sổ stream: Mac tắt tiếng, không gửi tay cầm (người chơi cầm tay cầm nối PS5, nhìn TV). Đã xác nhận: TV
      vẫn hiện game qua HDMI và tay cầm nối PS5 vẫn chơi được khi Mac stream. Giữ 1080p60 (OCR cần độ nét); chưa làm chạy nền/menu bar.
- [x] TvLink (Swift, Network.framework — không qua Rust): Bonjour `_vietsub._tcp` + WebSocket JSON (`sub`: câu + vùng + kiểu chữ;
      `screen`: khối dịch màn hình); TV mới vào nhận ngay trạng thái mới nhất; có test với client WebSocket thật.
      Chưa có mã ghép (chỉ là chữ phụ đề trong LAN).
- [x] App Android TV (`tv/`, Kotlin, minSdk 26): foreground service + `TYPE_APPLICATION_OVERLAY`, NsdManager tìm Mac, OkHttp
      WebSocket, vẽ phụ đề đúng chỗ phụ đề gốc + khối dịch màn hình; tự nối lại; `tv/install-tv.sh` cài + cấp quyền qua adb.
      Nếu Sony ẩn mục "hiển thị trên ứng dụng khác": cấp quyền qua `adb shell appops set <pkg> SYSTEM_ALERT_WINDOW allow`.
- **Xong khi:** chơi GTA 6 trên TV bằng HDMI, phụ đề Việt hiện đè lên, chậm hơn bản Mac ≤ 100 ms.
- **Thử thật (01/12, BRAVIA 4K VH22, Android 12):** cài qua `tv/install-tv.sh` (adb 5555, appops cấp quyền vẽ đè), TV tự tìm Mac
  0,3 s + nối 0,2 s; bản dịch (dịch màn hình: "PUT DOWN" → "BỎ XUỐNG") hiện đè lên hình HDMI ✅. Phải bật
  `usesCleartextTraffic` (Android 9+ chặn ws://). Sony chặn screencap/uiautomator → trạng thái app ghi ra logcat (`-s VietSubTV`).
  Chưa đo: trễ so với bản Mac; chưa có mã ghép.

### M6 – Hoàn thiện & phát hành (3–4 ngày)
- [ ] Onboarding: bật Remote Play, tạo tài khoản phụ, ghép máy, chọn chế độ.
- [ ] TTS tiếng Việt (AVSpeechSynthesizer), cài đặt, About có thông báo AGPL + link mã nguồn.
- [ ] Cập nhật tự động (Sparkle), ký + notarize, DMG.

---

## 5. Ngân sách độ trễ mục tiêu (bản Mac)

| Bước | Mục tiêu |
|---|---|
| Chờ chu kỳ quét (15 Hz) | ≤ 66 ms |
| Chữ ký + gate | < 2 ms |
| Vision OCR vùng phụ đề | 20–60 ms (đo) |
| T0 kho câu / T1 Apple Translation | ~1 ms / 50–150 ms |
| Vẽ overlay | 1 frame |
| **Tổng (câu mới, T1)** | **~150–250 ms** |
| T2 AI thay chữ | + 0,4–1 s, không chặn hiển thị |

---

## 6. Port sau khi Mac ổn
- **iOS/iPadOS**: dùng lại VietSubKit + lib + core; thay UI, input cảm ứng. Phân phối: AGPL vướng App Store →
  TestFlight/AltStore/sideload hoặc chợ thay thế ở EU; cân nhắc kỹ trước khi đầu tư.
- **Android/Android TV**: chiaki-ng Android + `vietsub-core` qua uniffi Kotlin; thay OCR = ML Kit, MT = ML Kit Translate.

## 7. Rủi ro
| Rủi ro | Giảm thiểu |
|---|---|
| Sony đổi giao thức qua firmware | patch mỏng, theo dõi upstream chiaki-ng, CI build lại hàng tuần |
| OCR sai trên nền sáng/font cách điệu | bench trên video thật, bật nền phụ đề, tiền xử lý luma |
| FoundationModels yêu cầu ngôn ngữ hệ thống/chất lượng VI chưa rõ | luôn có T1 + cloud dự phòng |
| macOS < 26 không có TranslationSession trực tiếp | view SwiftUI ẩn giữ session |
| Trễ do VideoToolbox/hiển thị | đo M1; chuyển Metal nếu cần |
