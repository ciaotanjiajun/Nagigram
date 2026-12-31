#!/usr/bin/env bash
# Nagigram Linux（amd64）打包脚本：生成 .deb 与便携 .tar.gz，并解包校验图标主色 / 原生库 / desktop。
# 用法：在 src/ 目录执行 bash tool/package_deb.sh
set -euo pipefail
cd "$(dirname "$0")/.."
SRC_DIR="$(pwd)"
BUNDLE=build/linux/x64/release/bundle
OUT="${OUT:-$SRC_DIR/../发布}"
DELIVERY="$OUT/交付"
VERSION=$(python3 - <<'PY'
import re
t = open('lib/core/app_version.dart', encoding='utf-8').read()
date = re.search(r"date\s*=\s*'([^']+)'", t).group(1)
pre = re.search(r"pre\s*=\s*(\d+)", t).group(1)
channel = re.search(r"channel\s*=\s*'([^']+)'", t).group(1)
print(f"{date}.{pre}" if channel == 'debug' else date)
PY
)
STAGE="${TMPDIR:-/tmp}/nagigram-deb-build/nagigram_${VERSION}_amd64"
DEB_NAME="Nagigram-Linux-${VERSION}-amd64.deb"
PORTABLE_NAME="Nagigram-Linux-Portable-${VERSION}-amd64.tar.gz"
PORTABLE_TOP="Nagigram-Linux-Portable-${VERSION}-amd64"

rm -rf "$STAGE"
mkdir -p "$STAGE/DEBIAN" "$STAGE/opt/nagigram" "$STAGE/usr/bin" "$STAGE/usr/share/applications" "$STAGE/usr/share/icons/hicolor/512x512/apps"

# 1) 用当前源码图标覆盖 bundle 资源，禁止复用旧缓存图标
mkdir -p "$BUNDLE/data/flutter_assets/assets"
cp -f assets/app_icon.png "$BUNDLE/data/flutter_assets/assets/app_icon.png"
# 2) 原生库：仅自研 Rust MTProto 核心，不再打包 TDLib
mkdir -p "$BUNDLE/lib"
if [ -f rust/target/release/libtelegram_core.so ]; then
  cp -f rust/target/release/libtelegram_core.so "$BUNDLE/lib/libtelegram_core.so"
elif [ -f rust/target/x86_64-unknown-linux-gnu/release/libtelegram_core.so ]; then
  cp -f rust/target/x86_64-unknown-linux-gnu/release/libtelegram_core.so "$BUNDLE/lib/libtelegram_core.so"
fi
# 纯 Rust 通话媒体引擎不再携带 ntgcalls 与 TDLib 动态库
rm -f "$BUNDLE/lib/libntgcalls.so" "$BUNDLE/lib/libtdjson.so"
if [ -f "$BUNDLE/lib/libtelegram_core.so" ]; then :; else
  echo "缺少原生库：请先把 libtelegram_core.so 放到 $BUNDLE/lib/" >&2; exit 1
fi
chmod 755 "$BUNDLE/nagigram" "$BUNDLE/lib/libtelegram_core.so"

cp -a "$BUNDLE/." "$STAGE/opt/nagigram/"
ln -s /opt/nagigram/nagigram "$STAGE/usr/bin/nagigram"

# 图标：按 hicolor 规范铺多个尺寸 + pixmaps
for sz in 48 128 256 512; do
  mkdir -p "$STAGE/usr/share/icons/hicolor/${sz}x${sz}/apps"
  STAGE="$STAGE" python3 - "$sz" <<'PY'
import os, sys
from PIL import Image
sz = int(sys.argv[1])
out = f"{os.environ['STAGE']}/usr/share/icons/hicolor/{sz}x{sz}/apps/nagigram.png"
im = Image.open("assets/app_icon.png").convert("RGBA")
im.resize((sz, sz), Image.LANCZOS).save(out)
PY
done
mkdir -p "$STAGE/usr/share/pixmaps"
cp assets/app_icon.png "$STAGE/usr/share/pixmaps/nagigram.png"

cat > "$STAGE/usr/share/applications/nagigram.desktop" <<'DESKTOP'
[Desktop Entry]
Name=Nagigram
GenericName=Telegram Client
Comment=第三方 Telegram 客户端（Rust + Flutter，非官方）
Exec=/opt/nagigram/nagigram %U
Icon=nagigram
Terminal=false
Type=Application
Categories=Network;InstantMessaging;Chat;
StartupNotify=true
StartupWMClass=im.rinagi.nagigram
DESKTOP

SIZE=$(du -sk "$STAGE" | cut -f1)
cat > "$STAGE/DEBIAN/control" <<CONTROL
Package: nagigram
Version: ${VERSION}
Section: net
Priority: optional
Architecture: amd64
Installed-Size: $SIZE
Depends: libc6 (>= 2.35), libstdc++6, libgtk-3-0, libglu1-mesa | libglu1, xdg-utils
Maintainer: Rinagi <106035468+ciaotanjiajun@users.noreply.github.com>
Homepage: https://github.com/ciaotanjiajun/Nagigram
Description: Nagigram - 第三方 Telegram 客户端
 Rust 核心 telegram_core · 纯 Rust WebRTC 通话媒体引擎 + Flutter 界面。
 支持扫码登录、多账号、频道、消息、翻译、广告过滤、隐私检测与免代理直连。
 非官方客户端，与 Telegram 官方无关联。
CONTROL

(cd "$STAGE" && find . -type f ! -path './DEBIAN/*' -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums)

cat > "$STAGE/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi
if command -v update-icon-caches >/dev/null 2>&1; then
  update-icon-caches /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
fi
if command -v xdg-desktop-menu >/dev/null 2>&1; then
  xdg-desktop-menu forceupdate >/dev/null 2>&1 || true
fi
if command -v kbuildsycoca5 >/dev/null 2>&1; then
  kbuildsycoca5 --noincremental >/dev/null 2>&1 || true
elif command -v kbuildsycoca6 >/dev/null 2>&1; then
  kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
fi
exit 0
POSTINST
cp "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/postrm"
chmod 755 "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/postrm"

mkdir -p "$OUT" "$DELIVERY"
dpkg-deb --build --root-owner-group "$STAGE" "$OUT/$DEB_NAME"
cp "$OUT/$DEB_NAME" "$DELIVERY/"

# 打包后解包核验：图标必须是浅紫底 #EADDFF + 纸飞机 #625B71（与音乐同款 Monet 双色）
VERIFY_DIR="${TMPDIR:-/tmp}/nagigram-deb-build/verify-${VERSION}"
rm -rf "$VERIFY_DIR"
mkdir -p "$VERIFY_DIR"
dpkg-deb -x "$OUT/$DEB_NAME" "$VERIFY_DIR"
python3 - "$VERIFY_DIR" <<'PY'
import os, sys
from collections import Counter
from PIL import Image

root = sys.argv[1]
targets = [
    os.path.join(root, 'usr/share/icons/hicolor/512x512/apps/nagigram.png'),
    os.path.join(root, 'opt/nagigram/data/flutter_assets/assets/app_icon.png'),
    os.path.join(root, 'usr/share/pixmaps/nagigram.png'),
]
BG = (234, 221, 255)   # #EADDFF
FG = (98, 91, 113)     # #625B71
for p in targets:
    if not os.path.isfile(p):
        raise SystemExit(f'打包后缺少图标：{p}')
    im = Image.open(p).convert('RGBA')
    opaque = [(r, g, b) for r, g, b, a in im.getdata() if a > 200]
    cnt = Counter(opaque)
    total = len(opaque)
    bg = cnt[BG]; fg = cnt[FG]
    top2 = [c for c, _ in cnt.most_common(2)]
    if bg / total < 0.55 or fg / total < 0.04:
        raise SystemExit(f'{p} 主色不符：背景#EADDFF={bg}/{total}，纸飞机#625B71={fg}/{total}，top2={top2}')
    if top2 != [BG, FG]:
        raise SystemExit(f'{p} 主导颜色不是 #EADDFF + #625B71：top2={top2}')
    print(f'ICON CHECK PASS {p}: size={im.size} bg={bg}/{total} plane={fg}/{total}')
for need in ['opt/nagigram/nagigram', 'opt/nagigram/lib/libtelegram_core.so',
             'opt/nagigram/data/flutter_assets/assets/app_icon.png']:
    fp = os.path.join(root, need)
    if not os.path.isfile(fp):
        raise SystemExit(f'缺少文件：{need}')
if not os.path.islink(os.path.join(root, 'usr/bin/nagigram')):
    raise SystemExit('缺少 /usr/bin/nagigram 符号链接')
for need in ['opt/nagigram/nagigram', 'opt/nagigram/lib/libtelegram_core.so']:
    fp = os.path.join(root, need)
    if not os.access(fp, os.X_OK):
        raise SystemExit(f'缺少可执行权限：{need}')
desktop = open(os.path.join(root, 'usr/share/applications/nagigram.desktop'), encoding='utf-8').read()
for line in ['\nName=Nagigram\n', '\nIcon=nagigram\n', '\nStartupWMClass=im.rinagi.nagigram\n']:
    if line not in desktop:
        raise SystemExit(f'nagigram.desktop 缺少：{line.strip()}')
print('BUNDLE CHECK PASS: 可执行、原生库、图标、desktop 均就绪')
PY

# Linux 便携版：完整 bundle 打成单一顶层目录 tar.gz，保留可执行权限
PORTABLE_ROOT="${TMPDIR:-/tmp}/nagigram-deb-build/portable-${VERSION}"
rm -rf "$PORTABLE_ROOT"
mkdir -p "$PORTABLE_ROOT/$PORTABLE_TOP"
cp -a "$BUNDLE/." "$PORTABLE_ROOT/$PORTABLE_TOP/"
chmod 755 "$PORTABLE_ROOT/$PORTABLE_TOP/nagigram"
tar -C "$PORTABLE_ROOT" -czf "$OUT/$PORTABLE_NAME" "$PORTABLE_TOP"
cp "$OUT/$PORTABLE_NAME" "$DELIVERY/"

ls -lh "$OUT/$DEB_NAME" "$OUT/$PORTABLE_NAME"
sha256sum "$OUT/$DEB_NAME" "$OUT/$PORTABLE_NAME"
dpkg-deb -I "$OUT/$DEB_NAME" | sed -n '1,28p'