#!/bin/zsh
# build-app.sh — 顺手打包链（无签名路线，2026-11-15 用户拍板）
产物：dist/顺手-<版本>.app + .dmg（拖拽安装：app + Applications 替身）
# 用法: zsh scripts/build-app.sh [--extra none|dot|brand] [--dmg]
set -e
cd "$(dirname "$0")/.."

VERSION="0.8.2"
BUILD="27"
BUNDLE_ID="com.llitgq.shunshou"
EXTRA="dot"   # 黑金底+右上角绿点（2026-11-15 用户拍板定稿，防下次打包忘带参数丢绿点）
DO_DMG=0
[[ "$*" == *"--dmg"* ]] && DO_DMG=1
# 扫描 --extra <值>
args=("$@")
for ((i=1; i<=$#args; i++)); do
  if [[ "${args[i]}" == "--extra" ]]; then EXTRA="${args[$((i+1))]}"; fi
done

echo "── ① 编译 release ──"
swift build -c release 2>&1 | grep -E "error:|Build complete" || { echo "编译失败"; exit 1; }

echo "── ② 渲染图标（extra=$EXTRA）──"
ICONSET="build/icon.iconset"
rm -rf build/icon.iconset build/tmp.iconset build/AppIcon.icns
swift scripts/render-icon.swift "$ICONSET" --extra "$EXTRA"
# iconutil 要求目录名 .iconset 结尾
cp -R "$ICONSET" build/tmp.iconset
iconutil -c icns build/tmp.iconset -o build/AppIcon.icns
rm -rf build/tmp.iconset

echo "── ③ 组装 .app ──"
APP="build/顺手.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Shunshou "$APP/Contents/MacOS/Shunshou"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# 作者头像（关于窗/启动页展示）：优先本机个人文件，缺失回退项目 assets/（2026-12-24 补：
# ~/.claudeFile/avatar-llitgq.png 已不存在，导致打包无头像、启动页灰占位圆）
if [[ -f ~/.claudeFile/avatar-llitgq.png ]]; then
  cp ~/.claudeFile/avatar-llitgq.png "$APP/Contents/Resources/avatar.png"
elif [[ -f "assets/avatar.png" ]]; then
  cp "assets/avatar.png" "$APP/Contents/Resources/avatar.png"
fi
# 收款码（支持作者窗）
for qr in support-wechat support-alipay; do
  [[ -f "素材/$qr.png" ]] && cp "素材/$qr.png" "$APP/Contents/Resources/$qr.png"
done
# 启动页素材(素材库模板接入,2026-12-23):瓦肯礼 GIF + 微信加好友码 + 联系图标
# SplashTemplate/ShunshouAbout 靠 Bundle 里有没有 spock-splash.gif 判定资源根,缺失会落回
# 本机项目 assets 路径(分发到别的机器断资源),故打包必带。
for r in spock-splash.gif wechat-qr.jpg github.png wechat.png bilibili.png bilibili.ico xhs.ico; do
  [[ -f "assets/$r" ]] && cp "assets/$r" "$APP/Contents/Resources/$r"
done
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>顺手</string>
	<key>CFBundleDisplayName</key><string>顺手</string>
	<key>CFBundleExecutable</key><string>Shunshou</string>
	<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
	<key>CFBundleShortVersionString</key><string>${VERSION}</string>
	<key>CFBundleVersion</key><string>${BUILD}</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>LSUIElement</key><true/>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSMicrophoneUsageDescription</key><string>语音输入需要使用麦克风。声音在本机识别，不上传。</string>
	<key>NSHumanReadableCopyright</key><string>© 2026 LLITGQ</string>
</dict>
</plist>
PLIST
# zh 资源夹占位（本地化框架需要时再补）
mkdir -p "$APP/Contents/Resources/zh_CN.lproj"

# ad-hoc 签名（2026-12-24 用户拍板改回，与 /Applications 正式版同链）：不依赖任何证书，
# TCC 授权（辅助功能/屏幕录制/麦克风）沿用老版记录，历次升级均保留。
# 前提：bundle ID 必须不变（com.llitgq.shunshou）。
echo "── ④ 签名（ad-hoc，同正式版）──"
codesign --force --deep --sign - "$APP" 2>&1 | grep -v "^$" || true
codesign --verify --deep "$APP" && echo "签名校验通过"

echo "── ④ 验证 ──"
plutil -lint "$APP/Contents/Info.plist"
ls "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ $DO_DMG == 1 ]]; then
  echo "── ⑤ 打 DMG（背景指引图+图标定位，见 make-dmg.sh）──"
  zsh scripts/make-dmg.sh "dist/顺手-${VERSION}.dmg"
  ls -la dist/*.dmg
fi

echo "✅ 完成: $APP"
