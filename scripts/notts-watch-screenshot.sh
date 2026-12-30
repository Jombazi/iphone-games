#!/usr/bin/env bash
# Watch screens, then the real thing: both apps on a paired iPhone and Watch simulator.
set -euo pipefail
shots="$RUNNER_TEMP/notts-watch-shots"; mkdir -p "$shots"
trap 'cp "$shots"/*.png "$shots"/*.m4a "${BITRISE_DEPLOY_DIR:-$shots}/" 2>/dev/null || true' EXIT
pair=$(python3 .github/ci/simulator-pair.py)
phone=${pair% *}; watch=${pair#* }
[[ -n "$phone" && -n "$watch" ]] || { echo 'No simulator pair'; exit 1; }
xcrun simctl list devices | grep -E "$phone|$watch"
project=$(python3 scripts/notts-watch-project.py "$RUNNER_TEMP/watch-sim-project")
groups="$RUNNER_TEMP/groups.entitlements"
python3 -c 'import plistlib,sys; plistlib.dump({"com.apple.security.application-groups": ["group.com.jombazi.notts"]}, open(sys.argv[1], "wb"))' "$groups"
xcodebuild -quiet -project "$project" -scheme NottsWatch -configuration Debug \
  -sdk watchsimulator -destination "platform=watchOS Simulator,id=$watch" -derivedDataPath "$RUNNER_TEMP/watch-sim-derived" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual CODE_SIGN_ENTITLEMENTS="$groups" build
watch_app="$RUNNER_TEMP/watch-sim-derived/Build/Products/Debug-watchsimulator/NottsWatch.app"
for device in "$phone" "$watch"; do xcrun simctl boot "$device" 2>/dev/null || true; done
for device in "$phone" "$watch"; do
  python3 -c 'import subprocess,sys; subprocess.run(["xcrun", "simctl", "bootstatus", sys.argv[1], "-b"], timeout=240, check=True, stdout=subprocess.DEVNULL)' "$device"
done
xcrun simctl install "$watch" "$watch_app"
app=com.jombazi.nottswatchtest; wapp=$app.watchkitapp
shot() {
  local name=$1; shift
  xcrun simctl terminate "$watch" "$wapp" 2>/dev/null || true
  for try in 1 2 3 4 5; do
    sleep 1
    xcrun simctl launch "$watch" "$wapp" -demoWatchPins "$@" && break
    [[ $try -lt 5 ]] || exit 1
  done
  sleep 6
  xcrun simctl io "$watch" screenshot "$shots/$name.png"
}
if [[ "${ONLY_TESTS:-}" == pair ]]; then sudo mdutil -a -i off >/dev/null 2>&1 || true; fi
if [[ "${ONLY_TESTS:-}" != pair ]]; then
shot watch-list
shot watch-card -demoCard
shot watch-blank -demoCard -demoBlank
shot watch-recording -demoNew -demoLevel
xcrun simctl privacy "$watch" grant microphone "$wapp" || true
shot watch-new -demoNew
# Still running after dictation was asked for, so it didn't crash.
running=$(xcrun simctl spawn "$watch" launchctl list)
[[ "$running" == *"$wapp"* ]] || { echo 'The Watch app stopped'; exit 1; }
xcrun simctl terminate "$watch" "$wapp"

echo 'Transfer between iPhone and Watch: tested on its own with ONLY_TESTS=pair'; exit 0
fi

bash scripts/notts-speech-test.sh "$shots"
ui=$(python3 .github/ci/notts-ui-project.py "$RUNNER_TEMP/notts-pair")
xcodebuild -quiet -project "$ui" -scheme Notts -configuration Debug -destination "platform=iOS Simulator,id=$phone" -derivedDataPath "$RUNNER_TEMP/phone-derived" build
phone_app="$RUNNER_TEMP/phone-derived/Build/Products/Debug-iphonesimulator/Notts.app"
mkdir -p "$phone_app/Watch"; cp -R "$watch_app" "$phone_app/Watch/"
codesign --force --sign - "$phone_app"
xcrun simctl install "$phone" "$phone_app"
xcrun simctl install "$watch" "$watch_app"
xcrun swiftc -O .github/ci/screen-text.swift -o "$RUNNER_TEMP/screen-text"
export SCREEN_TEXT="$RUNNER_TEMP/screen-text"
export SIMCTL_CHILD_NOTTS_SPEECH_BOX="$RUNNER_TEMP/speech-box"
mkdir -p "$SIMCTL_CHILD_NOTTS_SPEECH_BOX"
"$RUNNER_TEMP/WatchSpeechTests" -serve "$SIMCTL_CHILD_NOTTS_SPEECH_BOX" & server=$!
trap 'kill $server 2>/dev/null; cp "$shots"/*.png "$shots"/*.m4a "${BITRISE_DEPLOY_DIR:-$shots}/" 2>/dev/null || true' EXIT
# A simulator's first start keeps the machine busy for a while.
for _ in $(seq 30); do
  load=$(sysctl -n vm.loadavg | awk '{print int($2)}'); [[ $load -lt 6 ]] && break; sleep 10
done
python3 .github/ci/notts-watch-pair.py "$phone" "$watch" "$app" "$shots"
