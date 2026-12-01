#!/usr/bin/env bash
# Tạo video mẫu 1080p30 có phụ đề in cứng (nền chuyển động) từ sample.srt → build/bench/sample.mp4,
# để chạy bench không cần PS5:  swift run --package-path tools/bench bench build/bench/sample.mp4 --srt tools/bench/sample.srt
# Cần: brew install ffmpeg-full (bản ffmpeg thường không có filter `subtitles`/libass).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FFMPEG="$(brew --prefix ffmpeg-full 2>/dev/null)/bin/ffmpeg"
[ -x "$FFMPEG" ] || { echo "✗ Cần ffmpeg-full: brew install ffmpeg-full" >&2; exit 1; }
OUT="$ROOT/build/bench"
mkdir -p "$OUT"
cp "$ROOT/tools/bench/sample.srt" "$OUT/sample.srt" # filter subtitles không thích đường dẫn có ký tự lạ
DUR=$(tail -n 3 "$OUT/sample.srt" | sed -nE 's/.* --> ([0-9:]+),.*/\1/p' | awk -F: '{print $1*3600+$2*60+$3+2}')
# Cỡ chữ/viền gần kiểu phụ đề game (~40 px ở 1080p), nằm trong dải ROI mặc định 74–97% chiều cao.
"$FFMPEG" -hide_banner -loglevel error -y -f lavfi -i "testsrc2=size=1920x1080:rate=30" -t "$DUR" \
  -vf "subtitles=$OUT/sample.srt:force_style='FontName=Helvetica,FontSize=13,Outline=1.5,Shadow=0,MarginV=28'" \
  -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p "$OUT/sample.mp4"
echo "✓ $OUT/sample.mp4 (${DUR}s)"
