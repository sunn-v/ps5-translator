# Kế hoạch ps5vietsub

> **Ưu tiên hiện tại: bản macOS trước** — xem chi tiết ở `docs/PLAN-macos.md`. Bản P0 Android tạm dừng.

**Đã chốt:** fork chiaki-ng (AGPL-3.0, mở mã nguồn), dùng chung fork với dự án chuột-phím.
Thiết bị test: Sony Bravia (Android TV), Samsung Galaxy S23.

## Chế độ hiển thị
- **A. App TV vẽ đè lên HDMI** – hình gốc. Sony Android TV hỗ trợ tốt.
- **A+. TV tự chạy** – app TV tự mở Remote Play ngầm, OCR, vẽ đè HDMI, không cần điện thoại (P0 test 3).
- **B. Chơi qua app** – hình Remote Play kèm phụ đề, chạy trên mọi TV/box/PC.

## Pipeline chống trễ
đổi chữ → OCR ngay → bản dịch offline (~0,1 s) → AI streaming (tắt thinking) thay sau
→ kho câu dùng chung + tải trước câu kế tiếp.

## Giai đoạn
| | Thời gian | Nội dung |
|---|---|---|
| P0 | 2 tuần | ① OCR+dịch trên luồng (bản này) ② TV tự chạy khi đang ở HDMI ③ đo độ trễ |
| P1 | 4 tuần | App TV: chế độ A/A+/B |
| P2 | 3 tuần | App điện thoại: dịch, gửi phụ đề sang TV (mDNS + WebSocket, mã 8 số) |
| P3 | 2 tuần | Server: proxy AI, kho câu, billing |
| P4 | 3–4 tuần | Desktop (Qt chiaki-ng + chuột phím) |
| P5 | sau | LG/Samsung |
