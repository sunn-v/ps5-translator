#!/usr/bin/env bash
# Build vietsub-core (Rust) cho Apple: VietSubCoreFFI.xcframework + Swift binding sinh bởi uniffi.
#
#   ./core/build-apple.sh
#
# Ra: apple/VietSubKit/Frameworks/VietSubCoreFFI.xcframework
#     apple/VietSubKit/Sources/VietSubKit/Generated/vietsub_core.swift
# shortcut: chỉ arm64 macOS; thêm aarch64-apple-ios(-sim) vào xcframework khi port iOS.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/core"
TARGET=aarch64-apple-darwin
OUT="$ROOT/apple/VietSubKit/Frameworks/VietSubCoreFFI.xcframework"
GEN="$ROOT/apple/VietSubKit/Sources/VietSubKit/Generated"
STAGE="$ROOT/build/core-$TARGET"

echo "→ cargo build ($TARGET)"
# Cùng deployment target với app/ChiakiLib để linker không cảnh báo lệch phiên bản.
MACOSX_DEPLOYMENT_TARGET=15.0 cargo build -q --release -p vietsub-core --target "$TARGET"
LIB="$ROOT/core/target/$TARGET/release"

echo "→ uniffi-bindgen swift"
rm -rf "$STAGE" && mkdir -p "$STAGE/include/vietsub_coreFFI" "$GEN"
cargo run -q -p uniffi-bindgen -- generate --library "$LIB/libvietsub_core.dylib" \
  --language swift --out-dir "$STAGE/gen"
mv "$STAGE/gen/vietsub_core.swift" "$GEN/"
# Header + modulemap trong thư mục con riêng để không đụng modulemap của ChiakiLib.
mv "$STAGE/gen/vietsub_coreFFI.h" "$STAGE/include/vietsub_coreFFI/"
mv "$STAGE/gen/vietsub_coreFFI.modulemap" "$STAGE/include/vietsub_coreFFI/module.modulemap"

rm -rf "$OUT"
xcodebuild -create-xcframework -library "$LIB/libvietsub_core.a" -headers "$STAGE/include" -output "$OUT" >/dev/null
echo "✓ $OUT"
