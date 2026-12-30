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
mkdir -p "$RUNNER_TEMP/notts-watch-shots"
app=com.jombazi.nottswatchtest.watchkitapp
shot() {
  local name=$1; shift
  xcrun simctl terminate "$device" "$app" 2>/dev/null || true
  xcrun simctl launch "$device" "$app" -demoWatchPins "$@"
  sleep 6
  xcrun simctl io "$device" screenshot "$RUNNER_TEMP/notts-watch-shots/$name.png"
}
shot watch-list
shot watch-card -demoCard
shot watch-new -demoNew
# Still running after dictation was asked for, so it didn't crash.
xcrun simctl spawn "$device" launchctl list | grep -q "$app" || { echo 'The Watch app stopped'; exit 1; }
