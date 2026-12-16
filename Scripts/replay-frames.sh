#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp="$(mktemp -d .build/replay.XXXXXXXX)"
trap 'rm -rf "$tmp"' EXIT
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ -d "$sdk" && -z "${SDKROOT:-}" ]]; then export SDKROOT="$sdk"; fi
xcrun swiftc -parse-as-library -O -target "$(uname -m)-apple-macos14" \
    Sources/DiveMax/CapturedFrame.swift Benchmarks/FrameReplay.swift -o "$tmp/replay"
"$tmp/replay"
