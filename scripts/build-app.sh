#!/bin/zsh
# build-app.sh — 顺手打包链（无签名路线，2026-11-15 用户拍板）
产物：dist/顺手-<版本>.app + .dmg（拖拽安装：app + Applications 替身）
# 用法: zsh scripts/build-app.sh [--extra none|dot|brand] [--dmg]
set -e
cd "$(dirname "$0")/.."

VERSION="0.8.0"
BUILD="25"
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
# 作者头像（关于窗展示；文件缺失则跳过，关于窗显示 LL 占位圆）
if [[ -f ~/.claudeFile/avatar-llitgq.png ]]; then
  cp ~/.claudeFile/avatar-llitgq.png "$APP/Contents/Resources/avatar.png"
fi
# 收款码（支持作者窗）
for qr in support-wechat support-alipay; do
  [[ -f "素材/$qr.png" ]] && cp "素材/$qr.png" "$APP/Contents/Resources/$qr.png"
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

# ad-hoc 签名（免费无需账号）：bundle 有完整签名结构，Sequoia/Tahoe 上
# 大幅降低"已损坏"误判；真实下载仍走"仍要打开"，但不至于被判 damaged
echo "── ④ 签名（ad-hoc）──"
codesign --force --deep --sign - "$APP" 2>&1 | grep -v "^$" || true
codesign --verify --deep "$APP" && echo "签名校验通过"

echo "── ④ 验证 ──"
plutil -lint "$APP/Contents/Info.plist"
ls "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ $DO_DMG == 1 ]]; then
  echo "── ⑤ 打 DMG ──"
  rm -rf dist/dmg-src
  mkdir -p dist/dmg-src
  # 首次打开说明（未签名 app 的 Gatekeeper 绕行指引）——电脑小白不看长文：
  # 文件名即说明（dmg 里扫一眼文件名就知道被拦时想起谁），内容三行只留图形界面路径
  cat > "dist/dmg-src/⚠️双击被拦看这个.txt" << 'EOF'
双击「顺手」如果提示"无法打开，因为无法验证开发者"，这样做（只需要一次）：

1. 打开「系统设置」，搜索「隐私与安全性」
2. 拉到最下面
3. 点「仍要打开」，输入开机密码

以后就能正常双击打开了。
EOF
  cp -R "$APP" dist/dmg-src/
  ln -sf /Applications dist/dmg-src/Applications
  hdiutil create -volname "顺手" -srcfolder dist/dmg-src -ov -format UDZO \
    -o "dist/顺手-${VERSION}.dmg" 2>&1 | tail -2
  rm -rf dist/dmg-src   # 中间料用完即清（2026-11-15 用户问"怎么装了好几个"——不留重复 app 实体）
  ls -la dist/*.dmg
fi

echo "✅ 完成: $APP"
