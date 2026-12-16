#!/bin/sh
# A reproducible, read-only inventory. Prints only allowlisted module names.
set -eu
root="${1:-/Applications/ChatGPT.app}/Contents/Resources/Skydive.app/Contents"
exe="$root/MacOS/Skydive"
test -f "$exe" || { echo 'No Skydive application found in that bundle.' >&2; exit 1; }
export LC_ALL=C
for key in CFBundleShortVersionString CFBundleIdentifier LSMinimumSystemVersion; do
  printf '%s  ' "$key"
  /usr/libexec/PlistBuddy -c "Print :$key" "$root/Info.plist"
done
printf 'sha256  '
shasum -a 256 "$exe" | cut -d' ' -f1
echo "Linked frameworks (selection)"
otool -L "$exe" | awk -F/ '{print $NF}' | cut -d' ' -f1 | grep -Ex '(ScreenCaptureKit|VideoToolbox|LiveKitWebRTC|AVFAudio|Metal|Accessibility|ApplicationServices|SwiftUI|CoreGraphics|MetalKit|CoreMedia)' | sort -u
echo "Swift type names (selection)"
strings -a "$exe" | sed -nE 's/^_TtC[0-9]+(DesktopControl|Skydive|DesktopCapture|SkydiveTransceiver)[0-9]+(DesktopVideo|ScreenVideoEncoder|ExternalScreenFrame|AgentCursorView|SessionSteering|UserInputInterruption|ClickPacing|AppEventQueues|InkTracking|InkPlayback|PointerController|DesktopDrawingOverlay|LocalCommandExecutor|DisplayFrameFence|SharedControlCursors|DefaultMicrophone|MicrophoneMeter|DirectAudioDevice|DrawingFrameDecoder|ExternalScreenEncoder|PointerPassthrough|InkRegion)$/\1.\2/p' | sort -u
