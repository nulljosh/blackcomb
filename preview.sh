#!/bin/sh
# App Store preview video, in two steps. Everything lands in build/preview (git-ignored).
#   sh preview.sh record                 build, open on the simulator, record until Ctrl-C
#   sh preview.sh cut [start] [length]   cut from start for length seconds (0 and 25; Apple takes 15 to 30)
# DEVICE picks another simulator. cut needs ffmpeg.
set -eu
cd "$(dirname "$0")"
device="${DEVICE:-iPhone 17 Pro Max}"
out=build/preview
mkdir -p "$out"

case "${1:-}" in
record)
    (cd ios && xcodegen generate)
    xcodebuild build -quiet -project ios/Blackcomb.xcodeproj -scheme Blackcomb \
        -destination "platform=iOS Simulator,name=$device" -derivedDataPath build/derived
    xcrun simctl bootstatus "$device" -b
    open -a Simulator
    xcrun simctl install "$device" build/derived/Build/Products/Debug-iphonesimulator/Blackcomb.app
    trap 'xcrun simctl status_bar "$device" clear' EXIT
    xcrun simctl status_bar "$device" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
    # A new profile each take: no history on screen, and no welcome sheet.
    SIMCTL_CHILD_BLACKCOMB_PROFILE="take-$(date +%s)" \
        xcrun simctl launch --terminate-running-process "$device" com.nulljosh.lucarne
    echo "Recording. Use the app in the simulator, then press Ctrl-C here."
    # Ctrl-C ends the recording, not this script, so simctl can finish writing the file.
    trap : INT
    xcrun simctl io "$device" recordVideo --codec=h264 --force "$out/raw.mov" || true
    echo "Saved $out/raw.mov. Next: sh preview.sh cut"
    ;;
cut)
    start="${2:-0}"
    length="${3:-25}"
    case "$length" in
    1[5-9]|2[0-9]|30) ;;
    *)
        echo "Length must be 15 to 30 whole seconds." >&2
        exit 1
        ;;
    esac
    if [ ! -f "$out/raw.mov" ]; then
        echo "No recording at $out/raw.mov. Run sh preview.sh record, or put a take there." >&2
        exit 1
    fi
    # 886x1920, 30 fps, H.264 with stereo AAC: Apple's portrait iPhone preview format. The sound is silence.
    # simctl writes no frames while the screen is still, so the last frame is held to fill the length.
    ffmpeg -y -i "$out/raw.mov" -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=48000 \
        -filter_complex "[0:v]fps=30,tpad=stop=-1:stop_mode=clone,trim=start=$start:duration=$length,setpts=PTS-STARTPTS,scale=886:1920:force_original_aspect_ratio=increase,crop=886:1920,setsar=1,format=yuv420p[v]" \
        -map "[v]" -map 1:a -t "$length" \
        -c:v libx264 -profile:v high -level 4.0 -b:v 10M -maxrate 12M -bufsize 20M \
        -c:a aac -b:a 256k -movflags +faststart "$out/preview.mp4"
    echo "Saved $out/preview.mp4"
    ;;
*)
    echo "usage: sh preview.sh record | cut [start] [length]" >&2
    exit 1
    ;;
esac
