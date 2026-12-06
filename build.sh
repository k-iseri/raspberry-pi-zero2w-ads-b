#!/bin/bash
# Raspberry Pi OS (64-bit デスクトップ) + Flightradar24 フィーダー入りイメージを作る。
# 必要なもの: macOS (Apple silicon) / Docker Desktop 起動済み
#   ./build.sh            -> out/raspios-fr24.img
set -euo pipefail
cd "$(dirname "$0")"

# shellcheck disable=SC1091
[ -f config.env ] && . ./config.env

BASE_URL="${BASE_URL:-https://downloads.raspberrypi.com/raspios_arm64/images/raspios_arm64-2026-12-05/2026-12-05-raspios-trixie-arm64.img.xz}"
OUT_NAME="${OUT_NAME:-raspios-fr24.img}"
EXTRA_PACKAGES="${EXTRA_PACKAGES-fonts-noto-cjk}"
LOCALE="${LOCALE:-ja_JP.UTF-8}"
BASE_XZ="$(basename "$BASE_URL")"

mkdir -p cache out
if [ ! -f "cache/$BASE_XZ" ] || ! (cd cache && shasum -a 256 -c "$BASE_XZ.sha256" >/dev/null 2>&1); then
  echo ">> ベースイメージをダウンロード: $BASE_URL"
  curl -fL --progress-bar -o "cache/$BASE_XZ.sha256" "$BASE_URL.sha256"
  curl -fL --progress-bar -C - -o "cache/$BASE_XZ" "$BASE_URL"
fi
echo ">> SHA-256 検証"
(cd cache && shasum -a 256 -c "$BASE_XZ.sha256")

docker info >/dev/null 2>&1 || { echo "Docker が起動していません (open -a Docker)" >&2; exit 1; }

docker run --rm --privileged --platform linux/arm64 \
  -v "$PWD/cache:/cache:ro" -v "$PWD/scripts:/scripts:ro" -v "$PWD/out:/out" \
  -e BASE_XZ="$BASE_XZ" -e OUT_NAME="$OUT_NAME" \
  -e EXTRA_PACKAGES="$EXTRA_PACKAGES" -e GEN_LOCALES="en_GB.UTF-8 $LOCALE" \
  -e FULL_UPGRADE="${FULL_UPGRADE:-0}" -e INSTALL_TAR1090="${INSTALL_TAR1090:-1}" -e GROW_MB="${GROW_MB:-1024}" \
  debian:trixie-slim bash /scripts/build-in-container.sh

ls -lh "out/$OUT_NAME"
echo "次: config.env を編集して ./flash.sh を実行"
