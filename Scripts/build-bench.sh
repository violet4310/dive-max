#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CU_EVAL_TASK=${CU_EVAL_TASK:-dive-bench}
mkdir -p .build dist
tmp="$(mktemp -d .build/desk.XXXXXXXX)"
trap 'rm -rf "$tmp"' EXIT
base=Benchmarks/Desk
app="$tmp/同机实测.app"
mkdir -p "$app/Contents/MacOS"
cp "$base/Info.plist" "$app/Contents/"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ -d "$sdk" && -z "${SDKROOT:-}" ]]; then export SDKROOT="$sdk"; fi
xcrun swiftc -parse-as-library -O -target "$(uname -m)-apple-macos14" "$base"/*.swift -o "$app/Contents/MacOS/DiveBench"
codesign -f -s - --timestamp=none "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/DiveBench" --self-test
if [[ "${1:-}" != "--test" ]]; then
    ditto "$app" "dist/同机实测.app"
    codesign --verify --strict "dist/同机实测.app"
fi
