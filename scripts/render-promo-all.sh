#!/bin/zsh
# 宣传片 v2 · 阶段1：整段渲染 + 编码 + 无声拼接
# 用法: scripts/render-promo-all.sh
# 日志: 宣传片/render-all.log
set -e
cd /Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou
LOG=宣传片/render-all.log
SEGS=(s0 s1 s2 s3 s4 s5 s6 s7)

echo "=== 渲染开始 $(date '+%F %T') ===" | tee "$LOG"
T0=$(date +%s)
for seg in $SEGS; do
  echo "--- $seg 开始 $(date +%T)" | tee -a "$LOG"
  swift scripts/render-v2.swift --seg "$seg" --out-dir "宣传片/帧-v2/$seg" >> "$LOG" 2>&1
  echo "--- $seg 完成 $(date +%T)" | tee -a "$LOG"
done
T1=$(date +%s)
echo "=== 帧渲染全部完成，用时 $((T1-T0))s ===" | tee -a "$LOG"

mkdir -p 宣传片/段视频 宣传片/成片
for seg in $SEGS; do
  echo "--- 编码 $seg $(date +%T)" | tee -a "$LOG"
  ffmpeg -y -framerate 25 -i "宣传片/帧-v2/$seg/f%04d.png" \
    -vf scale=1920:1080 -c:v libx264 -crf 18 -preset medium -pix_fmt yuv420p \
    "宣传片/段视频/$seg.mp4" >> "$LOG" 2>&1
done
echo "=== 分段编码完成 $(date +%T) ===" | tee -a "$LOG"

: > /tmp/concat-v2.txt
for seg in $SEGS; do echo "file '段视频/$seg.mp4'" >> /tmp/concat-v2.txt
done
ffmpeg -y -f concat -safe 0 -i /tmp/concat-v2.txt -c copy \
  "宣传片/成片/顺手-宣传片-v2-nosound.mp4" >> "$LOG" 2>&1
echo "=== 无声成片完成 $(date +%T) ===" | tee -a "$LOG"
ffprobe -v error -show_entries format=duration,size -of default=noprint_wrappers=1 "宣传片/成片/顺手-宣传片-v2-nosound.mp4" | tee -a "$LOG"
echo "=== 阶段1 全部完成 $(date '+%F %T') ===" | tee -a "$LOG"
