#!/bin/bash
# All default checks operate on local sample data, with no real desktop target.
set -euo pipefail
cd "$(dirname "$0")/.."
export CU_EVAL_TASK="${CU_EVAL_TASK:-dive-max-check}"
speech=0
render=0
live=0
pairs=0
for name in "$@"; do
    case "$name" in
        --speech) speech=1 ;;
        --render) render=1 ;;
        --live) live=1 ;;
        --pairs) pairs=1 ;;
        *) echo "Usage: ./Scripts/check.sh [--speech] [--render] [--live] [--pairs]" >&2; exit 2 ;;
    esac
done
./Scripts/swift.sh test
cli=.build/debug/DiveMax
"$cli" --ui-check
./Scripts/build-bench.sh --test
python3 -IB Benchmarks/test_score.py
python3 -IB Benchmarks/check-workflow.py
python3 -IB Benchmarks/audit-workflows.py
python3 -IB Benchmarks/test_panels.py
python3 -IB Benchmarks/test_compare.py
python3 -IB Benchmarks/test_references.py
python3 -IB Benchmarks/references.py local --smoke
python3 -IB Benchmarks/references.py --inline local --smoke
python3 -IB Benchmarks/tablework.py local --smoke
python3 -IB Benchmarks/panels.py local --smoke
python3 -IB Scripts/agent-report.py
python3 -IB Scripts/desktop-report.py
python3 -IB Scripts/report.py
"$cli" --arena-check --report
"$cli" --bench
python3 -IB Scripts/check-endpoint.py
python3 -IB Scripts/check-overlap.py
if [[ $pairs == 1 ]]; then
    # Exercise comparison adapters with local replies. Never enable --cloud here.
    # Keep the ordinary gate offline on a fresh checkout.
    if [[ -f .build/wob/form-sequence.html && -f .build/wob/click-button-sequence.html ]]; then
        python3 -IB Benchmarks/web_compare.py local --smoke
    fi
    if [[ -f .build/todo/index.html ]]; then
        python3 -IB Benchmarks/checklists.py local --smoke
    fi
    python3 -IB Scripts/visual-trial.py 1 --model qwen
    python3 -IB Scripts/visual-trial.py 1 --model qwen --both-stream --reverse
    python3 -IB Scripts/visual-trial.py 2 --model qwen --chart
    python3 -IB Scripts/visual-trial.py 3 --model qwen --web --reverse
    echo "PASS · four local comparison scenarios including SSE on both sides"
fi
if [[ $speech == 1 || $live == 1 ]]; then
    [[ $(sw_vers -productVersion | cut -d. -f1) -ge 26 ]] || { echo '音频回放需要 macOS 26 或更新系统' >&2; exit 1; }
    ./Scripts/synthesize.sh
    if [[ $speech == 1 ]]; then
        python3 -IB Scripts/voice-trial.py
        "$cli" --voice-trial-check
    fi
    if [[ $live == 1 ]]; then python3 -IB Scripts/check-live.py; fi
fi
if [[ $render == 1 ]]; then
    "$cli" --render
    sips -g pixelWidth -g pixelHeight .build/previews/export.png
fi
echo "PASS · Dive Max checks"
