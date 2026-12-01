#!/usr/bin/env bash
# Cài VietSub TV lên TV Sony (Google TV) qua mạng, cấp quyền vẽ đè, mở app.
#
#   ./tv/install-tv.sh 192.168.1.50            # IP:5555 (Gỡ lỗi qua mạng / ADB debugging)
#   ./tv/install-tv.sh 192.168.1.50:37123      # Google TV 12+: cổng của "Gỡ lỗi không dây"
#
# Chuẩn bị trên TV (một lần): Cài đặt → Hệ thống → Giới thiệu → bấm "Bản dựng hệ điều hành" 7 lần;
# Cài đặt → Hệ thống → Tuỳ chọn nhà phát triển → bật Gỡ lỗi USB / Gỡ lỗi không dây. Google TV 12+ cần ghép
# một lần: `adb pair <IP>:<cổng ghép> <mã>` (cổng và mã hiện ở mục Gỡ lỗi không dây → Ghép đôi bằng mã).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
ADB="${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}"
TARGET="${1:?Cách dùng: $0 <IP-TV>[:cổng]}"
[[ "$TARGET" == *:* ]] || TARGET="$TARGET:5555"
PKG=cafe.getapps.vietsub.tv
APK="$ROOT/app/build/outputs/apk/debug/app-debug.apk"

if [ ! -f "$APK" ]; then
  (cd "$ROOT" && JAVA_HOME="${JAVA_HOME:-/Library/Java/JavaVirtualMachines/jdk-17.jdk/Contents/Home}" \
    ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}" ./gradlew -q :app:assembleDebug)
fi
"$ADB" connect "$TARGET"
"$ADB" -s "$TARGET" install -r "$APK"
# Google TV hay ẩn mục "Hiển thị trên ứng dụng khác": cấp thẳng bằng appops.
"$ADB" -s "$TARGET" shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow
"$ADB" -s "$TARGET" shell am start -n "$PKG/.MainActivity"
echo "✓ Đã cài và mở VietSub TV trên $TARGET"
