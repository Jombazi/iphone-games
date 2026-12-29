#!/usr/bin/env bash
# Build the device Watch companion, then stamp its two unsigned bundles with
# an ad-hoc App Group hint for the user's eventual re-signer.
set -euo pipefail
app=${1:?Pass the iPhone app bundle}
work=${2:?Pass a temporary directory}
project=$(python3 scripts/notts-watch-project.py "$work/watch-project")
xcodebuild -quiet -project "$project" -scheme NottsWatch -configuration Debug \
  -sdk watchos -destination 'generic/platform=watchOS' \
  -derivedDataPath "$work/watch-derived" CODE_SIGNING_ALLOWED=NO build
watch="$work/watch-derived/Build/Products/Debug-watchos/NottsWatch.app"
widget="$watch/PlugIns/NottsWatchWidget.appex"
test -d "$widget"
python3 - "$work/watch-entitlements.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump({'com.apple.security.application-groups': ['group.com.jombazi.notts.watchtest']}, f)
PY
codesign --force --sign - --timestamp=none --entitlements "$work/watch-entitlements.plist" --generate-entitlement-der "$widget"
codesign --force --sign - --timestamp=none --entitlements "$work/watch-entitlements.plist" --generate-entitlement-der "$watch"
codesign --verify --strict --deep "$watch"
mkdir -p "$app/Watch"
cp -R "$watch" "$app/Watch/"
