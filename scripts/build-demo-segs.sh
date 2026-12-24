#!/bin/zsh
# build-demo-segs.sh — 演示动画帧序列 → 1920x1080 视频段 v3：zoompan 跟焦特写镜头
# 镜头语言（调研 Raycast/CleanShot/Screen Studio 定案 2026-12-20）：
#   0-0.5s 全景交代 → 0.5-T1s 平滑推近操作焦点（Screen Studio 式 auto zoom）→ 特写保持
# 实现: crop 16:9 全景 → zoompan 逐帧插值缩放（中心锚定+越界 clamp）
# 输入: 宣传片/素材/演示动画/{1..9}/  帧序列（2080x1840 @4x 矢量渲染，放大无损）
# 输出: 宣传片/素材/演示动画/0N-<名>.mp4（1080p）
set -e
cd "$(dirname "$0")/.."

SRC="宣传片/素材/演示动画"
FPS=25
T0=0.5   # 全景保持时长

# 段定义: 目录|帧前缀|输出名|特写宽px|特写左x|特写上y|推近完成时刻T1
SEGS=(
  "1|截图标注|01-截图标注|1500|240|420|1.0"
  "2|OCR 提取文字|02-OCR|1100|900|60|0.9"
  "3|一键翻译|03-翻译|1100|900|60|0.9"
  "4|语音输入|04-语音|1400|340|900|0.8"
  "5|快捷启动|05-快捷启动|1400|340|500|0.7"
  "6|APP 贴边收纳|06-贴边|1300|700|460|1.2"
  "7|剪贴板历史|07-剪贴板|1250|800|380|0.8"
  "8|图片压缩|08-图片|1350|640|420|0.9"
  "9|查找大文件|09-大文件|1500|250|430|1.4"
)

for seg in "${SEGS[@]}"; do
  IFS='|' read -r dir prefix name cfw cfx cfy t1 <<< "$seg"
  frames="$SRC/$dir"
  n=$(ls "$frames"/*.png 2>/dev/null | wc -l | tr -d ' ')
  if [[ "$n" == "0" ]]; then echo "⚠️ 跳过 $dir（无帧）"; continue; fi
  # zoom/锚点预计算
  z1=$(echo "2080 / $cfw" | bc -l)
  cfh=$(echo "$cfw / 1.7778" | bc -l)
  ucx=$(echo "($cfx + $cfw / 2) / 2080" | bc -l)
  ucy=$(echo "($cfy + $cfh / 2 - 336) / 1169" | bc -l)
  echo "── $name（$n 帧，zoom ${z1} @${t1}s）"
  ffmpeg -y -v error -framerate $FPS -i "$frames/${prefix}_f%05d.png" \
    -vf "crop=2080:1169:0:336,zoompan=z='1+(${z1}-1)*clip((time-${T0})/(${t1}-${T0}),0,1)':x='max(0,min(iw-iw/zoom,iw*(${ucx}-0.5/zoom)))':y='max(0,min(ih-ih/zoom,ih*(${ucy}-0.5/zoom)))':d=1:s=1920x1080:fps=${FPS},format=yuv420p" \
    -c:v libx264 -preset fast -crf 18 "$SRC/$name.mp4"
done
echo "✅ 段素材（跟焦特写版）全部就绪"
