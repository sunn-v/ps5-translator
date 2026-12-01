#!/usr/bin/env bash
# Dựng VietSub.app (arm64). Cùng kiểu build-mac.sh của VNKey:
#
#   ./scripts/build-mac.sh          ký Developer ID + hardened runtime + notarize + .dmg
#   ./scripts/build-mac.sh --fast   ký ad-hoc, bỏ notarize (chỉ chạy trên máy này)
#
# Notarize cần (làm một lần):
#   xcrun notarytool store-credentials "VietSubNotary" --apple-id … --team-id … --password …
#   và .env.local ở gốc repo có NOTARY_KEYCHAIN_PROFILE="VietSubNotary"
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[ -f .env.local ] && { set -a; source .env.local; set +a; }

PRODUCT=VietSub
BUNDLE_ID=cafe.getapps.vietsub
FAST=0
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=1 ;;
    *) echo "✗ Không hiểu tham số: $arg" >&2; exit 1 ;;
  esac
done

# ─── Thư viện native ─────────────────────────────────────────────
[ -d chiaki-ng/lib ] || ./scripts/setup.sh
# chiaki build lâu và ít đổi: chỉ build khi chưa có; xoá xcframework để build lại.
[ -d apple/VietSubKit/Frameworks/ChiakiLib.xcframework ] || ./native/build-chiaki-apple.sh
./core/build-apple.sh

# ─── App ─────────────────────────────────────────────────────────
echo "→ xcodegen + xcodebuild Release"
(cd apple && xcodegen generate -q)
xcodebuild -project apple/VietSubMac.xcodeproj -scheme VietSubMac -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/xcode CODE_SIGNING_ALLOWED=NO -quiet build
rm -rf "build/$PRODUCT.app"
cp -R "build/xcode/Build/Products/Release/$PRODUCT.app" "build/$PRODUCT.app"
APP="build/$PRODUCT.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")

# ─── Ký ──────────────────────────────────────────────────────────
if [ -z "${APPLE_SIGNING_IDENTITY:-}" ]; then
  APPLE_SIGNING_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | grep "Developer ID Application:" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)
fi
if [ "$FAST" = 1 ] || [ -z "${APPLE_SIGNING_IDENTITY:-}" ]; then
  [ "$FAST" = 1 ] || { echo "✗ Không thấy cert \"Developer ID Application\" trong Keychain." >&2; exit 1; }
  # Ký bằng cert Apple Development (theo hash, vì tên có thể trùng) để chữ ký ổn định giữa các lần build:
  # ký ad-hoc thì mỗi bản build là "app lạ" với Keychain → hỏi mật khẩu mỗi lần mở.
  DEV_ID=$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development:" | head -n 1 | awk '{print $2}')
  codesign --force --sign "${DEV_ID:--}" --identifier "$BUNDLE_ID" "$APP"
  echo "✓ Xong: $APP  (bản nhanh, ký $([ -n "$DEV_ID" ] && echo "Apple Development" || echo ad-hoc), chưa notarize - đừng đưa cho ai)"
  exit 0
fi
echo "→ Ký bằng: $APPLE_SIGNING_IDENTITY"
codesign --force --sign "$APPLE_SIGNING_IDENTITY" --timestamp --options runtime --identifier "$BUNDLE_ID" "$APP"

# ─── Notarize .app rồi .dmg ──────────────────────────────────────
if [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]; then
  NOTARY_ARGS=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_PASSWORD:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ]; then
  NOTARY_ARGS=(--apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID")
else
  echo "✗ Chưa có thông tin notary: đặt NOTARY_KEYCHAIN_PROFILE trong .env.local (xem đầu file)." >&2
  exit 1
fi

ZIPDIR=$(mktemp -d)
ditto -c -k --keepParent "$APP" "$ZIPDIR/app.zip"
echo "→ Gửi .app cho Apple (1-3 phút)"
xcrun notarytool submit "$ZIPDIR/app.zip" "${NOTARY_ARGS[@]}" --wait
rm -rf "$ZIPDIR"
xcrun stapler staple "$APP"

DMG="build/${PRODUCT}_${VERSION}_arm64.dmg"
STAGING=$(mktemp -d)
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
hdiutil create -volname "$PRODUCT" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGING"
codesign --force --sign "$APPLE_SIGNING_IDENTITY" --timestamp "$DMG"
echo "→ Gửi .dmg cho Apple"
xcrun notarytool submit "$DMG" "${NOTARY_ARGS[@]}" --wait
xcrun stapler staple "$DMG"

echo "✓ Xong - đã ký, notarize và dán tem: $APP, $DMG"
