#!/usr/bin/env bash
# Watch screens, then the real thing: both apps on a paired iPhone and Watch simulator.
set -euo pipefail
shots="$RUNNER_TEMP/notts-watch-shots"; mkdir -p "$shots"
read -r phone watch < <(python3 - <<'PY'
import json, subprocess
def sim(*a): return subprocess.run(['xcrun', 'simctl', *a], capture_output=True, text=True, check=True).stdout
devices = {d['udid']: (d, r) for r, ds in json.loads(sim('list', 'devices', 'available', '-j'))['devices'].items() for d in ds}
pairs = [(p['phone']['udid'], p['watch']['udid']) for p in json.loads(sim('list', 'pairs', '-j'))['pairs'].values()]
pairs = [p for p in pairs if p[0] in devices and p[1] in devices]
if not pairs:
    phones = [u for u, (d, r) in devices.items() if 'iOS' in r and d['name'].startswith('iPhone')]
    watches = [u for u, (d, r) in devices.items() if 'watchOS' in r]
    sim('pair', watches[0], phones[0]); pairs = [(phones[0], watches[0])]
print(*pairs[0])
PY
)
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
  xcrun simctl launch "$watch" "$wapp" -demoWatchPins "$@"
  sleep 6
  xcrun simctl io "$watch" screenshot "$shots/$name.png"
}
shot watch-list
shot watch-card -demoCard
shot watch-blank -demoCard -demoBlank
shot watch-new -demoNew
# Still running after dictation was asked for, so it didn't crash.
xcrun simctl spawn "$watch" launchctl list | grep -q "$wapp" || { echo 'The Watch app stopped'; exit 1; }
xcrun simctl terminate "$watch" "$wapp"

ui=$(python3 .github/ci/notts-ui-project.py "$RUNNER_TEMP/notts-pair")
xcodebuild -quiet -project "$ui" -scheme Notts -configuration Debug -destination "platform=iOS Simulator,id=$phone" -derivedDataPath "$RUNNER_TEMP/phone-derived" build
phone_app="$RUNNER_TEMP/phone-derived/Build/Products/Debug-iphonesimulator/Notts.app"
mkdir -p "$phone_app/Watch"; cp -R "$watch_app" "$phone_app/Watch/"
codesign --force --sign - "$phone_app"
xcrun simctl install "$phone" "$phone_app"
xcrun simctl install "$watch" "$watch_app"
python3 .github/ci/notts-watch-pair.py "$phone" "$watch" "$app" "$shots"
