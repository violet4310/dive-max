#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
voice="$(say -v '?' | awk '/^Tingting.*zh_CN/ && !found { sub(/[[:space:]]+zh_CN.*/,""); print; found=1 }')"
[[ -n "$voice" ]] || { echo "需要系统中文语音 Tingting" >&2; exit 1; }
mkdir -p .build
say -v "$voice" -o .build/command.aiff "点击海岸。"
say -v "$voice" -r 140 -o .build/live.aiff "我想看看海边的风景。"
say -v "$voice" -r 158 -o .build/seed-task.aiff "请把海报背景换成金黄色的沙漠。"
say -v "$voice" -r 169 -o .build/seed-web.aiff "请点击起跑后选择骑自行车出行。"
say -v "$voice" -r 158 -o .build/seed-spot.aiff "请在图片中圈出发光的圆盘。"
say -v "$voice" -r 162 -o .build/seed-clicks.aiff "请点击海岸，然后点击月亮。"
say -v "$voice" -r 155 -o .build/seed-ax.aiff "请点击网格，然后点击应用。"
