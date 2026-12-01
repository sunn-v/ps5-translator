#!/usr/bin/env bash
# Build chiaki-ng lib/ (C) thành 1 thư viện tĩnh arm64 macOS rồi đóng ChiakiLib.xcframework.
#
#   ./native/build-chiaki-apple.sh
#
# Cần: ./scripts/setup.sh đã chạy (có chiaki-ng/), Xcode, cmake, protoc,
#      brew install openssl@3 opus json-c libevent
# Ra:  apple/VietSubKit/Frameworks/ChiakiLib.xcframework
#
# Mọi phụ thuộc (OpenSSL, opus, json-c, libevent, curl, miniupnpc, nanopb, jerasure) được gộp
# vào một .a để app không phụ thuộc dylib Homebrew lúc chạy.
# shortcut: chỉ arm64 macOS, dùng .a Homebrew (deployment target = macOS của máy build);
#           khi làm iOS phải build OpenSSL/opus/... cho iOS (external-project) thay vì Homebrew.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/chiaki-ng"
BUILD="$ROOT/build/chiaki-macos-arm64"
OUT="$ROOT/apple/VietSubKit/Frameworks/ChiakiLib.xcframework"

[ -d "$SRC/lib" ] || { echo "✗ Chưa có chiaki-ng/. Chạy ./scripts/setup.sh trước." >&2; exit 1; }
for f in openssl@3 opus json-c libevent; do
  brew --prefix "$f" >/dev/null 2>&1 || { echo "✗ Thiếu $f: brew install $f" >&2; exit 1; }
done
BREW_SSL="$(brew --prefix openssl@3)"

# nanopb cần module python `protobuf`; Python Homebrew chặn pip toàn cục nên dùng venv riêng.
PY="$ROOT/build/pyenv/bin/python3"
if ! "$PY" -c 'import google.protobuf' 2>/dev/null; then
  python3 -m venv "$ROOT/build/pyenv"
  "$ROOT/build/pyenv/bin/pip" install -q protobuf
fi

echo "→ CMake configure"
cmake -S "$SRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DPYTHON_EXECUTABLE="$PY" \
  -DCHIAKI_ENABLE_TESTS=OFF -DCHIAKI_ENABLE_CLI=OFF -DCHIAKI_ENABLE_GUI=OFF \
  -DCHIAKI_ENABLE_SETSU=OFF -DCHIAKI_ENABLE_STEAMDECK_NATIVE=OFF -DCHIAKI_ENABLE_STEAM_SHORTCUT=OFF \
  -DCHIAKI_ENABLE_FFMPEG_DECODER=OFF -DCHIAKI_ENABLE_PI_DECODER=OFF -DCHIAKI_ENABLE_SPEEX=OFF \
  -DCHIAKI_LIB_MINIUPNPC_EXTERNAL_PROJECT=ON \
  -DOPENSSL_ROOT_DIR="$BREW_SSL" -DOPENSSL_USE_STATIC_LIBS=ON \
  -DOpus_INCLUDE_DIRS="$(brew --prefix opus)/include" \
  -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF \
  -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DCURL_DISABLE_LDAP=ON \
  >/dev/null

echo "→ Build chiaki-lib"
cmake --build "$BUILD" --target chiaki-lib -j"$(sysctl -n hw.ncpu)" >/dev/null

echo "→ Gộp thư viện tĩnh"
LIBS=(
  "$BUILD/lib/libchiaki.a"
  $(find "$BUILD/third-party" "$BUILD/_deps" -name '*.a' 2>/dev/null)   # nanopb, jerasure, gf-complete, curl, miniupnpc
  "$BREW_SSL/lib/libssl.a" "$BREW_SSL/lib/libcrypto.a"
  "$(brew --prefix opus)/lib/libopus.a"
  "$(brew --prefix json-c)/lib/libjson-c.a"
  "$(brew --prefix libevent)/lib/libevent.a"
)
STAGE="$BUILD/stage"
rm -rf "$STAGE" && mkdir -p "$STAGE/include"
libtool -static -no_warning_for_no_symbols -o "$STAGE/libChiaki.a" "${LIBS[@]}" 2>/dev/null

# Header đặt trong include/chiaki/ (đúng kiểu <chiaki/x.h> mà header gốc dùng); modulemap đặt cạnh
# để không đụng modulemap của xcframework khác khi Xcode gộp header vào cùng thư mục include.
cp -R "$SRC/lib/include/chiaki" "$STAGE/include/chiaki"
cp "$BUILD/lib/include/chiaki/config.h" "$STAGE/include/chiaki/config.h"   # bản CMake sinh theo option đã bật
rm -f "$STAGE/include/chiaki/ffmpegdecoder.h" "$STAGE/include/chiaki/pidecoder.h"
cat > "$STAGE/include/chiaki/module.modulemap" <<'EOF'
module ChiakiLib {
  header "session.h"
  header "discoveryservice.h"
  header "regist.h"
  header "opusdecoder.h"
  header "log.h"
  export *
}
EOF

rm -rf "$OUT"
xcodebuild -create-xcframework -library "$STAGE/libChiaki.a" -headers "$STAGE/include" -output "$OUT" >/dev/null
echo "✓ $OUT ($(du -sh "$STAGE/libChiaki.a" | cut -f1))"
