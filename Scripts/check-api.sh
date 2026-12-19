#!/bin/bash
# Opt in to one paid request scenario. Only the built-in poster and generated speech are used.
set -euo pipefail
cd "$(dirname "$0")/.."
export CU_EVAL_TASK="${CU_EVAL_TASK:-dive-cloud-check}"
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ]] || { echo "验收脚本需要 macOS 26"; exit 1; }
case "${1:-}" in
    --resume) ./Scripts/synthesize.sh; args=("--duplex-check" "--cloud" "--resume") ;;
    --refer) ./Scripts/synthesize.sh; args=("--duplex-check" "--cloud" "--refer") ;;
    --onset) ./Scripts/synthesize.sh; args=("--duplex-check" "--cloud" "--history" "--onset") ;;
    --history) ./Scripts/synthesize.sh; args=("--duplex-check" "--cloud" "--history") ;;
    --duplex) ./Scripts/synthesize.sh; args=("--duplex-check" "--cloud") ;;
    --during) ./Scripts/synthesize.sh; args=("--duplex-check" "--cloud" "--during") ;;
    --interrupt) ./Scripts/synthesize.sh; args=("--duplex-check" "--cloud" "--interrupt") ;;
    --actions) args=("--api-check") ;;
    --vision) args=("--api-check" "--pixels") ;;
    --spot) args=("--api-check" "--spot") ;;
    --voice-spot) ./Scripts/synthesize.sh; args=("--api-check" "--voice" "--spot") ;;
    --web-voice) ./Scripts/synthesize.sh; args=("--probe" "--voice" "--cloud" "--arena=2" "--layout=B") ;;
    --follow-up) ./Scripts/synthesize.sh; args=("--api-check" "--follow-up") ;;
    --voice) ./Scripts/synthesize.sh; args=("--api-check" "--voice") ;;
    --voice-clicks) ./Scripts/synthesize.sh; args=("--api-check" "--voice-clicks") ;;
    --voice-ax) ./Scripts/synthesize.sh; args=("--probe" "--spoken" "--zh" "--cloud") ;;
    --voice-planner) ./Scripts/synthesize.sh; args=("--api-check" "--voice-clicks" "--force-planning") ;;
    *) echo "指定一个真实 API 场景，可能计费。只使用内置海报或独立测试网页和合成语音。"
       echo "Usage: ./Scripts/check-api.sh --duplex | --interrupt | --during | --history | --onset | --resume | --refer | --actions | --vision | --spot | --voice-spot | --voice | --voice-clicks | --voice-planner | --voice-ax | --web-voice | --follow-up"; exit 2 ;;
esac
./Scripts/swift.sh build
exec .build/debug/DiveMax "${args[@]}"
