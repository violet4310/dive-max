#!/bin/bash
# The --cloud path uses the staged example only. --render makes no network call.
set -euo pipefail
cd "$(dirname "$0")/.."
export CU_EVAL_TASK=dive-web-film
command -v ffmpeg >/dev/null || { echo "需要 ffmpeg" >&2; exit 1; }
cli=.build/debug/DiveMax
case "${1:-}" in
    --cloud)
        ./Scripts/swift.sh build
        ./Scripts/synthesize.sh
        result="$(mktemp .build/film-log.XXXXXXXX)"
        trap 'rm -f "$result"' EXIT
        "$cli" --probe --arena=2 --layout=C --voice --cloud --record-fixture | tee "$result"
        grep -q 'PASS · foreground preserved' "$result"
        film="$(awk '/^FILM /{print $2}' "$result")"
        [[ $film =~ ^web-film-[0-9A-F-]+$ ]] || exit 1
        cp .build/seed-web.aiff ".build/$film/audio.aiff"
        ;;
    --render)
        film="${2:-}"
        [[ $film =~ ^web-film-[0-9A-F-]+$ ]] || exit 1
        ./Scripts/swift.sh build
        ;;
    *) echo "Usage: ./Scripts/web-film.sh --cloud  (真实 API，可能计费)" >&2; exit 2 ;;
esac
mkdir -p dist
folder=".build/$film"
"$cli" --render-web "$film"
ffmpeg -nostdin -y -v error -framerate 25 -i "$folder/replay-%d.jpg" -i "$folder/audio.aiff" \
    -filter_complex '[0:v]format=yuv420p[v];[1:a]adelay=1200:all=1,apad[a]' \
    -map '[v]' -map '[a]' -shortest -c:v libx264 -threads 3 -crf 16 -preset fast \
    -c:a aac -b:a 112k -ar 44100 -movflags +faststart "$folder/film.mp4"
mv "$folder/film.mp4" "dist/Dive Max 语音操作网页.mp4"
echo "$PWD/dist/Dive Max 语音操作网页.mp4"
