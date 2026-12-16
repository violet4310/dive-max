#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -x "dist/Dive Max.app/Contents/MacOS/DiveMax" ]]; then ./Scripts/build.sh; fi
open "dist/Dive Max.app"
