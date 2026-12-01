# P0 – Kịch bản test

## Bản thử nghiệm làm gì
Khi đang stream, mỗi ~66 ms app chụp **dải phụ đề** (10–90% ngang, 74–97% dọc khung hình),
so độ khác để biết phụ đề đổi, rồi chạy ML Kit OCR → dịch EN→VI offline (ML Kit Translate)
→ hiện chữ ở đáy màn hình. Mỗi câu ghi 1 dòng log thời gian.

Lần đầu app tải model dịch ~30 MB, cần có mạng.

## Test 1 – Điện thoại S23 (chơi qua app)
1. PS5: Settings → System → Remote Play → bật. Đăng nhập **tài khoản PSN phụ** trên PS5.
2. Mở VietSub P0 → đăng ký máy (PIN ở Remote Play → Link Device) → kết nối.
3. GTA 6: Settings → Subtitles: **On**, cỡ chữ **lớn nhất**, nền phụ đề **bật**.
4. Chơi 10–15 phút có hội thoại, lái xe, menu.

## Test 2 – TV Sony Bravia (chơi qua app, cách B)
Cài cùng APK lên TV (`adb connect <IP-TV>` sau khi bật Developer options → USB/Network debugging).
Lặp lại test 1 với tay cầm nối vào TV.

## Gửi lại cho mình
- File log: `Android/data/com.metallic.chiaki.vietsub/files/vietsub/vietsub-*.csv`
  (`adb pull /sdcard/Android/data/com.metallic.chiaki.vietsub/files/vietsub/ .`)
- Logcat lọc tag: `adb logcat -s VietSub`
- Vài ảnh chụp lúc phụ đề sai/thiếu.
- Model chính xác của TV: Settings → System → About.

Cột CSV: `copy_ms` (chụp khung), `ocr_ms`, `translate_ms`, `total_ms` (từ lúc chụp tới lúc sẵn sàng hiện).
Chưa tính độ trễ của luồng Remote Play và thời gian chờ chu kỳ quét (tối đa 66 ms).
