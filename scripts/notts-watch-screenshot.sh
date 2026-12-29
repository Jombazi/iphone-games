#!/usr/bin/env bash
set -euo pipefail
project=$(python3 scripts/notts-watch-project.py "$RUNNER_TEMP/watch-sim-project")
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; watches=[v for k,vs in d.items() if "watchOS" in k for v in vs if v.get("isAvailable")]; print(watches[0]["udid"] if watches else "")')
[[ -n "$device" ]] || { echo 'No available watchOS simulator runtime/device'; exit 1; }
xcodebuild -quiet -project "$project" -scheme NottsWatch -configuration Debug \
  -sdk watchsimulator -destination "platform=watchOS Simulator,id=$device" \
  -derivedDataPath "$RUNNER_TEMP/watch-sim-derived" CODE_SIGNING_ALLOWED=NO build
xcrun simctl boot "$device" || true
python3 -c 'import subprocess,sys; subprocess.run(["xcrun", "simctl", "bootstatus", sys.argv[1], "-b"], timeout=90, check=True)' "$device"
xcrun simctl install "$device" "$RUNNER_TEMP/watch-sim-derived/Build/Products/Debug-watchsimulator/NottsWatch.app"
xcrun simctl launch "$device" com.jombazi.notts.watchtest.watchkitapp -demoWatchPins
sleep 5
mkdir -p "$RUNNER_TEMP/notts-watch-shots"
xcrun simctl io "$device" screenshot "$RUNNER_TEMP/notts-watch-shots/watch-demo.png"
