#!/bin/bash
# Uses two MIT-licensed static test inputs, no mic, no screen capture, no real mouse.
set -euo pipefail
cd "$(dirname "$0")/.."
export CU_EVAL_TASK=dive-changing-screen
if [[ $# -gt 2 || ( $# -eq 2 && "$2" != --release && "$2" != --fast ) ]]; then echo "选项仅支持 --release 或 --fast" >&2; exit 2; fi
case "${1:-}" in
    --blue-to-red|--red-to-blue) ;;
    *) echo "Usage: ./Scripts/changing-screen.sh --blue-to-red | --red-to-blue [--release | --fast]  (单次真实 API，可能计费)" >&2; exit 2 ;;
esac
./Scripts/swift.sh build
mkdir -p .build
/usr/bin/say -o .build/color-query.aiff "$(cat Research/Opensky/prompt.txt)"
/usr/bin/afconvert .build/color-query.aiff -f WAVE -d LEI16@16000 -c 1 .build/color-query.wav
.build/debug/DiveMax --changing-screen "$@"
