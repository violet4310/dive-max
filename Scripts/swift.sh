#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
compat=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [[ -d "$compat" && -z "${SDKROOT:-}" ]]; then export SDKROOT="$compat"; fi
export SDKROOT="${SDKROOT:-$(xcrun --show-sdk-path)}"
verb="$1"; shift
opts=(--disable-sandbox --sdk "$SDKROOT" -j 3)
if [[ $verb == test ]]; then
    opts+=(--disable-xctest)
    base="$(xcode-select -p)"
    fw=$base/Library/Developer/Frameworks
    plugin=$base/usr/lib/swift/host/plugins/testing
    [[ ! -d "$fw/Testing.framework" ]] || opts+=(-Xswiftc -F -Xswiftc "$fw" -Xlinker -F -Xlinker "$fw" -Xlinker -rpath -Xlinker "$fw")
    [[ ! -d "$plugin" ]] || opts+=(-Xswiftc -plugin-path -Xswiftc "$plugin")
fi
exec swift "$verb" "${opts[@]}" "$@"
