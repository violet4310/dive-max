#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CU_EVAL_TASK=dive-max-walkthrough
case "${1:-}" in
    --cloud) args=(--walkthrough --cloud); audio=.build/seed-task.aiff; name="Dive Max 云端实测.mp4" ;;
    "") args=(--walkthrough); audio=.build/command.aiff; name="Dive Max 演示.mp4" ;;
    *) echo "Usage: ./Scripts/walkthrough.sh [--cloud]" >&2; exit 2 ;;
esac
command -v ffmpeg >/dev/null || { echo "此演示脚本需要 ffmpeg" >&2; exit 1; }
./Scripts/swift.sh build
./Scripts/synthesize.sh
mkdir -p dist
frames="$(mktemp -d .build/walkthrough.XXXXXXXX)"
trap 'rm -rf "$frames"' EXIT
.build/debug/DiveMax "${args[@]}" "$frames"
ffmpeg -nostdin -v error -y -f concat -safe 1 -i "$frames/timeline.txt" -i "$audio" \
    -filter_complex "[0:v]fps=24,scale=1500:-2:flags=lanczos,format=yuv420p[v];[1:a]adelay=$(cat "$frames/audio-ms"):all=1,apad[a]" \
    -map "[v]" -map "[a]" -shortest -c:v libx264 -threads 3 -preset fast -crf 17 \
    -c:a aac -b:a 96k -ar 44100 -movflags +faststart "$frames/demo.mp4"
mv "$frames/demo.mp4" "dist/$name"
echo "$PWD/dist/$name"
