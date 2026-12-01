#!/usr/bin/env bash
# Tải chiaki-ng đúng commit đã thử, kéo submodule, rồi áp các patch của ps5vietsub.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHIAKI_COMMIT=43728af2e639fecb8a7af1cd68c29820a40de973
cd "$ROOT"
if [ ! -d chiaki-ng/.git ]; then
  git clone https://github.com/streetpea/chiaki-ng.git chiaki-ng
fi
cd chiaki-ng
git fetch -q origin "$CHIAKI_COMMIT" || true
git checkout -q -B vietsub "$CHIAKI_COMMIT"
git submodule update --init --recursive \
  third-party/nanopb third-party/jerasure third-party/gf-complete third-party/curl \
  android/app/src/main/cpp/oboe
git -c user.name=vietsub -c user.email=vietsub@local am -q "$ROOT"/patches/*.patch
echo "Xong. Mở thư mục: $ROOT/chiaki-ng/android bằng Android Studio."
