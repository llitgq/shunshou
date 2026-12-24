#!/bin/zsh
# make-dmg.sh — 定制拖拽安装 dmg：背景指引图 + 图标精确定位（2026-12-20 立项）
# 用法: zsh scripts/make-dmg.sh <输出.dmg> [背景图.png]
#   背景图缺省时自动调 render-dmg-bg.swift 自绘（黑金底，与图标同视觉语言）
# 布局常量（逻辑像素）与 render-dmg-bg.swift 共用——箭头与真实图标位置由同一组数字保证对齐
set -e
cd "$(dirname "$0")/.."

OUT_DMG="${1:?用法: zsh scripts/make-dmg.sh <输出.dmg> [背景图.png]}"
BG_PNG="$2"

W=880; H=467
ICON_SIZE=128
LEFT_CX=300; RIGHT_CX=580; ICON_CY=245
TOP_CHROME=68   # 窗口顶部 chrome（标题栏+标签栏，2026-12-20 AX 实测）；底部路径栏 28px 关不掉，背景按 467 设计拉伸后视觉仍对齐（用户验收版）

if [[ -z "$BG_PNG" ]]; then
  BG_PNG="build/dmg-bg.png"
  echo "── ⑤a 渲染背景指引图 ──"
  swift scripts/render-dmg-bg.swift --out "$BG_PNG" --w $W --h $H --icon-size $ICON_SIZE \
    --left-cx $LEFT_CX --right-cx $RIGHT_CX --icon-cy $ICON_CY
fi

echo "── ⑤b 造读写盘并挂载 ──"
STAGE_DMG="build/dmg-stage.dmg"
MNT="build/dmg-mnt"
hdiutil detach "$MNT" >/dev/null 2>&1 || true   # 上次失败残留清理
rm -f "$STAGE_DMG"; rm -rf "$MNT"; mkdir -p "$MNT"
hdiutil create -size 400m -fs "HFS+" -volname "顺手" -ov "$STAGE_DMG" >/dev/null
hdiutil attach "$STAGE_DMG" -mountpoint "$MNT" -nobrowse -noautoopen >/dev/null

echo "── ⑤c 布置卷内容 ──"
cp -R "build/顺手.app" "$MNT/顺手.app"
ln -sf /Applications "$MNT/Applications"
mkdir "$MNT/.background"
cp "$BG_PNG" "$MNT/.background/background.png"

echo "── ⑤d Finder 定制窗口 ──"
# 注意：AppleScript 含中文卷名/文件名，必须经 UTF-8 脚本文件执行——
# osascript 读 stdin(heredoc) 时中文按错误编码解析，item 名乱码会报 -10010（2026-12-20 实测）
cat > build/dmg-custom.applescript <<EOF
tell application "Finder"
  activate
  open POSIX file "$PWD/$MNT"
  delay 0.6
  set bgAlias to POSIX file "$PWD/$MNT/.background/background.png" as alias
  tell front Finder window
    try
      set toolbar visible to false
      set statusbar visible to false
    end try
    set current view to icon view
    set bounds to {120, 60, $((120+W)), $((60+H+TOP_CHROME))}
    tell its icon view options
      set arrangement to not arranged
      set icon size to $ICON_SIZE
      set text size to 14
      set background picture to bgAlias
    end tell
  end tell
  set position of item "顺手.app" of front Finder window to {$LEFT_CX, $ICON_CY}
  set position of item "Applications" of front Finder window to {$RIGHT_CX, $ICON_CY}
  delay 0.4
  close front Finder window
end tell
EOF
osascript build/dmg-custom.applescript
rm -f build/dmg-custom.applescript

echo "── ⑤e 收盘转压缩 dmg ──"
sleep 2   # 等 Finder 写盘 .DS_Store
hdiutil detach "$MNT" >/dev/null || diskutil eject "$MNT" >/dev/null
rm -f "$OUT_DMG"
hdiutil convert "$STAGE_DMG" -format UDZO -o "$OUT_DMG" >/dev/null
rm -f "$STAGE_DMG"
echo "✅ dmg 完成: $OUT_DMG"
