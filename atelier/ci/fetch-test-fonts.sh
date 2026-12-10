#!/usr/bin/env bash
# 取 app/test 要用的字体（ATELIER，非上游文件）：与上游 .github/workflows/ci.yml 的「Download the fonts」同一组版本，
# 但不需要 apt / sudo——直接从 Ubuntu 归档下载 .deb、只解出字体文件，适合 gp 这类没有 root 的开发机与 svc 的自建 runner。
#
#   atelier/ci/fetch-test-fonts.sh [目标目录]      缺省 ~/.cache/atelier-go/test-fonts
#
# 之后：DSH_TEST_FONT_DIR=<目标目录> flutter test ...
# NotoColorEmoji.ttf 也放在同一目录；golden 用到 emoji 时，测试引擎经 fontconfig 找它，所以另把目录登记进
# ~/.config/fontconfig/conf.d/（只加一行 <dir>，不动系统字体）。
set -euo pipefail
DEST=${1:-$HOME/.cache/atelier-go/test-fonts}
NOTO_CJK_VERSION=20230817+repack1-3
NOTO_EMOJI_VERSION=v2.051
EMOJI_SHA256=72a635cb3d2f3524c51620cdde406b217204e8a6a06c6a096ff8ed4b5fd6e27b
POOL=${UBUNTU_POOL:-http://archive.ubuntu.com/ubuntu/pool}

have() { [ -f "$DEST/NotoSansCJK-Light.ttc" ] && [ -f "$DEST/NotoSansCJK-Regular.ttc" ] && [ -f "$DEST/NotoSansCJK-Bold.ttc" ] && [ -f "$DEST/NotoColorEmoji.ttf" ]; }
if ! have; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  for pkg in fonts-noto-cjk fonts-noto-cjk-extra; do
    curl -fsSL --retry 3 -o "$tmp/$pkg.deb" "$POOL/main/f/fonts-noto-cjk/${pkg}_${NOTO_CJK_VERSION}_all.deb"
    dpkg-deb -x "$tmp/$pkg.deb" "$tmp/unpacked"
  done
  mkdir -p "$DEST"
  cp "$tmp"/unpacked/usr/share/fonts/opentype/noto/NotoSansCJK-{Regular,Bold,Light}.ttc "$DEST/"
  curl -fsSL --retry 3 -o "$DEST/NotoColorEmoji.ttf" "https://raw.githubusercontent.com/googlefonts/noto-emoji/$NOTO_EMOJI_VERSION/fonts/NotoColorEmoji.ttf"
fi
echo "$EMOJI_SHA256  $DEST/NotoColorEmoji.ttf" | sha256sum -c --quiet -
conf=$HOME/.config/fontconfig/conf.d/60-atelier-go-test-fonts.conf
if [ ! -f "$conf" ] || ! grep -q "<dir>$DEST</dir>" "$conf"; then
  mkdir -p "$(dirname "$conf")"
  printf '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "fonts.dtd">\n<fontconfig><dir>%s</dir></fontconfig>\n' "$DEST" > "$conf"
  fc-cache -f "$DEST" >/dev/null 2>&1 || true
fi
echo "$DEST"
