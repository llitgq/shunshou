#!/bin/zsh
# make-promo.sh — 顺手 40s 宣传片合成管线（2026-12-20）
# 用法: zsh scripts/make-promo.sh [--dry]
#   正式: 素材目录 宣传片/素材/ 放 01-截图标注.mov ~ 08-查找大文件.mov（2048x1152 全屏录屏）
#   --dry: 用定版帧静帧冒充素材段，只验证 ffmpeg 管线连通
# 时间轴: 开场2.5s + 8段×3.4s(xfade0.3重叠) + 三连屏3×1.3s + 收尾5.5s ≈ 40s
set -e
cd "$(dirname "$0")/.."

SRC="宣传片/素材/演示动画"
FR="宣传片/帧"
BGM="宣传片/bgm/bgm-candidate1.mp3"
OUT="宣传片/成片/顺手-宣传片-v1.mp4"
DRY=0
[[ "$*" == *"--dry"* ]] && DRY=1

W=2048; H=1152; FPS=25; XF=0.3
FONT="/System/Library/Fonts/PingFang.ttc"

# 每段: 文件名|字幕|快捷键|时长（9 功能全进片，贴边/大文件加长档撑满 40s）
SEGS=(
  "01-截图标注|截图标注|⌥A|3.4"
  "02-OCR|OCR 提字|⌥S|3.0"
  "03-翻译|截屏翻译|⌥T|3.0"
  "04-语音|语音输入|⌥V|3.4"
  "05-快捷启动|快捷启动|⌘⌥A|3.0"
  "06-贴边|贴边收纳||3.8"
  "07-剪贴板|剪贴板历史|⌘⇧V|3.0"
  "08-图片|图片工具||3.0"
  "09-大文件|查找大文件||3.6"
)

TMP="build/promo"
rm -rf "$TMP"; mkdir -p "$TMP"

# ── ① 段素材预处理：统一转 2048x1152/25fps + 裁时长 + 字幕层叠加 ──
# （本机 ffmpeg 无 drawtext，字幕走 Swift 预渲染透明层 + overlay，黑金胶囊样式）
seg_prep() {
  local in_file="$1" label="$2" hotkey="$3" dur="$4" out="$5" ov="$6"
  swift scripts/render-promo-overlay.swift --label "$label" --hotkey "$hotkey" --out "$ov" >/dev/null
  local vf="scale=$W:$H:force_original_aspect_ratio=increase,crop=$W:$H,fps=$FPS"
  local -a loopopt=()
  [[ "$in_file" == *.png ]] && loopopt=(-loop 1)   # 静帧输入转持续流，否则输出只有一帧
  ffmpeg -y -v error "${loopopt[@]}" -i "$in_file" -i "$ov" \
    -filter_complex "[0:v]${vf}[bg];[bg][1:v]overlay=0:0" \
    -t "$dur" -an -c:v libx264 -preset fast -crf 18 "$out"
}

i=1
for seg in "${SEGS[@]}"; do
  IFS='|' read -r f label hotkey dur <<< "$seg"
  src="$SRC/$f.mp4"
  if [[ $DRY == 1 || ! -f "$src" ]]; then
    src="$FR/00-开场.png"
  fi
  echo "── 段$i: $label (${dur}s) ← $src"
  seg_prep "$src" "$label" "$hotkey" "$dur" "$TMP/seg$i.mp4" "$TMP/ov$i.png"
  ((i++))
done

# ── ② 定版帧段（开场 / 三连 / 收尾，Ken Burns 缓推）──
frame_seg() {
  local img="$1" dur="$2" out="$3"
  local frames=$(( $(echo "${dur} * ${FPS} / 1" | bc) ))
  # 变量名一律花括号: $frames:s 会被 zsh 当修饰符语法吞掉后半段（实测坑）
  ffmpeg -y -v error -loop 1 -i "$img" -vf "zoompan=z='min(zoom+0.0005,1.07)':d=${frames}:s=${W}x${H}:fps=${FPS}" -t "${dur}" -c:v libx264 -preset fast -crf 18 "$out"
}
frame_seg "$FR/00-开场.png" 3.0 "$TMP/f0.mp4"
frame_seg "$FR/90-价值1.png" 1.4 "$TMP/fv1.mp4"
frame_seg "$FR/91-价值2.png" 1.4 "$TMP/fv2.mp4"
frame_seg "$FR/92-价值3.png" 1.4 "$TMP/fv3.mp4"
frame_seg "$FR/95-收尾.png" 6.0 "$TMP/fend.mp4"

# ── ③ xfade 串联全部 ──
# 顺序: f0 → 8段 → fv1 → fv2 → fv3 → fend，段间 xfade 0.3s
files=("$TMP/f0.mp4" "$TMP/seg1.mp4" "$TMP/seg2.mp4" "$TMP/seg3.mp4" "$TMP/seg4.mp4" "$TMP/seg5.mp4" \
       "$TMP/seg6.mp4" "$TMP/seg7.mp4" "$TMP/seg8.mp4" "$TMP/seg9.mp4" \
       "$TMP/fv1.mp4" "$TMP/fv2.mp4" "$TMP/fv3.mp4" "$TMP/fend.mp4")

# zsh 数组 1 起: files[1]=f0 首输入，files[2..14] 依次 xfade 接入
inputs=()
for idx in {2..14}; do
  inputs+=(-i "${files[$idx]}")
done
cur_len=3.0
filterchain=""
for idx in {2..14}; do
  d=$(ffprobe -v quiet -show_entries format=duration -of csv=p=0 "${files[$idx]}")
  offset=$(echo "$cur_len - $XF" | bc -l)
  # ffmpeg 输入序号 0 起: files[idx] = 输入 idx-1；输出标签按逻辑号 [v2..v14]
  inB=$((idx-1))
  inA=$([ $idx -eq 2 ] && echo "[0:v]" || echo "[v$((idx-1))]")
  # 注意: offset 后紧跟 [ 必须花括号隔开，否则 zsh 把 [v2] 当变量下标解析成空值
  filterchain+="${filterchain:+;}${inA}[${inB}:v]xfade=transition=fade:duration=$XF:offset=${offset}[v$idx]"
  cur_len=$(echo "$offset + $d" | bc -l)
done
filter="$filterchain"

echo "── 串联合成（总长 ≈ $cur_len s）──"
ffmpeg -y -v error -i "${files[1]}" "${inputs[@]}" -filter_complex "$filter" -map "[v14]" \
  -c:v libx264 -preset fast -crf 18 "$TMP/video.mp4"

# ── ④ BGM 混音（截长+首尾淡入淡出）──
total=$cur_len
fade_start=$(echo "$total - 1.5" | bc -l)
ffmpeg -y -v error -i "$TMP/video.mp4" -i "$BGM" \
  -filter_complex "[1:a]atrim=0:$total,afade=t=in:d=0.6,afade=t=out:st=$fade_start:d=1.5,volume=0.9[a]" \
  -map 0:v -map "[a]" -c:v copy -c:a aac -shortest "$OUT"

echo "✅ 成片: $OUT ($(ffprobe -v quiet -show_entries format=duration -of csv=p=0 "$OUT")s)"
