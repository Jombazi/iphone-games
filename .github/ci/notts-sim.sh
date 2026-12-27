#!/usr/bin/env bash
# Build an app for the iOS Simulator on a macOS GitHub runner and take real screenshots.
# Usage: sim_screenshots.sh <slug> <out-dir> "<name>|<launch args>" ...
#   e.g. sim_screenshots.sh four-in-a-row shots "start|" "mid|-demo 3,3,2,4" "win|-demo 0,0,1,1,2,2,3"
# The app reads its own launch arguments (ProcessInfo) to preset a state.
set -euo pipefail
slug=${1:?slug}; out=${2:?out dir}; shift 2
app_dir="apps/$slug"
bundle_id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["bundle_id"])' "$app_dir/app.json")
title=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["title"])' "$app_dir/app.json")
work="${RUNNER_TEMP:-/tmp}/sim"; app="$work/$slug.app"
rm -rf "$work"; mkdir -p "$app" "$out"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
widget_min=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("widget_min_ios", "16.1"))' "$app_dir/app.json")
sources=("$app_dir/App.swift"); [[ -f "$app_dir/Shared.swift" ]] && sources+=("$app_dir/Shared.swift")
sources+=("$app_dir/Vault.swift" "$app_dir/Live.swift" "$app_dir/NoteNaming.swift" "$app_dir/Markdown.swift" "$app_dir/RichText.swift" "$app_dir/Editor.swift" "$app_dir/Panels.swift" "$app_dir/Theme.swift" "$app_dir/EditorStyle.swift" "$app_dir/Settings.swift" "$app_dir/Attachment.swift")
xcrun --sdk iphonesimulator swiftc -parse-as-library -O -sdk "$sdk" \
  -target "$(uname -m)-apple-ios$widget_min-simulator" "${sources[@]}" -o "$app/$slug"
appex=""
if [[ -f "$app_dir/Widget.swift" ]]; then
  appex="$app/PlugIns/Widget.appex"; mkdir -p "$appex"
  wsrc=("$app_dir/Widget.swift"); [[ -f "$app_dir/Shared.swift" ]] && wsrc+=("$app_dir/Shared.swift")
  xcrun --sdk iphonesimulator swiftc -parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain -O -sdk "$sdk" -module-name Widget \
    -target "$(uname -m)-apple-ios$widget_min-simulator" "${wsrc[@]}" -o "$appex/Widget"
fi
share_appex=""
if [[ -f "$app_dir/Share.swift" ]]; then
  share_appex="$app/PlugIns/Share.appex"; mkdir -p "$share_appex"
  xcrun --sdk iphonesimulator swiftc -parse-as-library -Xlinker -e -Xlinker _NSExtensionMain -O -sdk "$sdk" -module-name Share \
    -target "$(uname -m)-apple-ios$widget_min-simulator" "$app_dir/Share.swift" $([[ -f "$app_dir/Shared.swift" ]] && echo "$app_dir/Shared.swift") -o "$share_appex/Share"
fi
icon_plist=""
if [[ -d "$app_dir/Assets.xcassets" ]]; then
  icon_plist="$work/asset-info.plist"
  xcrun --sdk iphonesimulator actool "$app_dir/Assets.xcassets" --compile "$app" \
    --platform iphonesimulator --target-device iphone --minimum-deployment-target 16.0 \
    --app-icon AppIcon --output-partial-info-plist "$icon_plist" >/dev/null
fi
APP_DIR="$app_dir" python3 - "$app/Info.plist" "$bundle_id" "$slug" "$title" "$icon_plist" "$appex" "$share_appex" <<'PY'
import plistlib, sys
out, bundle, slug, title, icons, appex, share_appex = sys.argv[1:]
info = {'CFBundleIdentifier': bundle, 'CFBundleExecutable': slug, 'CFBundleDisplayName': title,
        'CFBundleName': title, 'CFBundleInfoDictionaryVersion': '6.0', 'CFBundlePackageType': 'APPL',
        'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '1', 'CFBundleSupportedPlatforms': ['iPhoneSimulator'],
        'MinimumOSVersion': '16.0', 'LSRequiresIPhoneOS': True, 'UIDeviceFamily': [1], 'UILaunchScreen': {}}
if icons:
    info['CFBundleIcons'] = plistlib.load(open(icons, 'rb'))['CFBundleIcons']
if appex:
    info['NSSupportsLiveActivities'] = True
    plistlib.dump({'CFBundleIdentifier': bundle + '.widget', 'CFBundleExecutable': 'Widget', 'CFBundleName': 'Widget',
                   'CFBundleDisplayName': title, 'CFBundleInfoDictionaryVersion': '6.0', 'CFBundlePackageType': 'XPC!',
                   'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '1', 'CFBundleSupportedPlatforms': ['iPhoneSimulator'],
                   'MinimumOSVersion': '16.0', 'UIDeviceFamily': [1],
                   'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension'}}, open(appex + '/Info.plist', 'wb'))
import json, os
cfg = json.load(open(os.path.join(os.environ['APP_DIR'], 'app.json'))) if os.environ.get('APP_DIR') else {}
info['MinimumOSVersion'] = cfg.get('min_ios', '16.0')
if cfg.get('camera_usage'):
    info['NSCameraUsageDescription'] = cfg['camera_usage']
if cfg.get('url_schemes'):
    info['CFBundleURLTypes'] = [{'CFBundleURLName': bundle, 'CFBundleURLSchemes': cfg['url_schemes']}]
if share_appex:
    plistlib.dump({'CFBundleIdentifier': bundle + '.share', 'CFBundleExecutable': 'Share', 'CFBundleName': 'Share',
                   'CFBundleDisplayName': title, 'CFBundleInfoDictionaryVersion': '6.0', 'CFBundlePackageType': 'XPC!',
                   'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '1', 'CFBundleSupportedPlatforms': ['iPhoneSimulator'],
                   'MinimumOSVersion': '16.0', 'UIDeviceFamily': [1],
                   'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.share-services',
                                   'NSExtensionPrincipalClass': 'ShareViewController',
                                   'NSExtensionAttributes': {'NSExtensionActivationRule': {
                                       'NSExtensionActivationSupportsText': True,
                                       'NSExtensionActivationSupportsWebURLWithMaxCount': 1,
                                       'NSExtensionActivationSupportsImageWithMaxCount': 1}}}},
                  open(share_appex + '/Info.plist', 'wb'))
plistlib.dump(info, open(out, 'wb'))
PY
[[ -n "$appex" ]] && codesign --force --sign - "$appex"
[[ -n "$share_appex" ]] && codesign --force --sign - "$share_appex"
codesign --force --sign - "$app"
udid=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = [d for runtime, ds in json.load(sys.stdin)["devices"].items() if "iOS" in runtime for d in ds]
pick = [d for d in devices if d["name"] in ("iPhone 16 Pro", "iPhone 16", "iPhone 15 Pro")] or [d for d in devices if d["name"].startswith("iPhone")]
print(pick[0]["udid"])')
xcrun simctl boot "$udid" || true
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl status_bar "$udid" override --time 9:41 --batteryLevel 100 --cellularBars 4 || true
xcrun simctl install "$udid" "$app"
for shot in "$@"; do
  name=${shot%%|*}; rest=${shot#*|}; args=${rest%%|*}; other=""
  [[ "$rest" == *"|"* ]] && other=${rest#*|}
  xcrun simctl terminate "$udid" "$bundle_id" 2>/dev/null || true
  # shellcheck disable=SC2086
  xcrun simctl launch "$udid" "$bundle_id" $args >/dev/null
  sleep 5
  if [[ -n "$other" ]]; then xcrun simctl launch "$udid" "$other" >/dev/null; sleep 4; fi
  xcrun simctl io "$udid" screenshot "$out/$name.png" >/dev/null
  echo "screenshot $out/$name.png"
done
