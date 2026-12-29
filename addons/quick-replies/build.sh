#!/usr/bin/env bash
# Builds dist/QuickReplies.dylib for iPhone, then tests the same code in the simulator.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/quickreplies.XXXXXX")
mkdir -p dist

build() { # sdk target output
  local sdk; sdk=$(xcrun --sdk "$1" --show-sdk-path)
  xcrun --sdk "$1" clang -fobjc-arc -fvisibility=hidden -O2 -Wall -Werror -isysroot "$sdk" -target "$2" -c Hooks.m -o "$work/Hooks-$1.o"
  xcrun --sdk "$1" swiftc -swift-version 5 -parse-as-library -O -module-name QuickReplies -emit-library \
    -import-objc-header Hooks.h -sdk "$sdk" -target "$2" QuickReplies.swift "$work/Hooks-$1.o" \
    -framework Security -Xlinker -install_name -Xlinker @executable_path/Frameworks/QuickReplies.dylib -o "$3"
  for name in _hqr_anyview _hqrItemAdd _hqrItemCopyMatching _hqrItemUpdate _hqrItemDelete; do
    xcrun nm -gU "$3" | grep -q " $name\$" || { echo "missing $name"; exit 1; }
  done
}

build iphoneos arm64-apple-ios26.0 dist/QuickReplies.dylib
strip -x dist/QuickReplies.dylib
xcrun vtool -show-build dist/QuickReplies.dylib

app="$work/Host.app"
mkdir -p "$app/Frameworks"
build iphonesimulator arm64-apple-ios26.0-simulator "$app/Frameworks/QuickReplies.dylib"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.jombazi.quickreplies.host</string>
<key>CFBundleExecutable</key><string>Host</string>
<key>CFBundleName</key><string>Host</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>26.0</string>
<key>UILaunchScreen</key><dict/>
<key>UIFileSharingEnabled</key><true/>
<key>LSSupportsOpeningDocumentsInPlace</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
cat > "$work/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>application-identifier</key><string>TESTTEAM.com.jombazi.quickreplies.host</string>
<key>keychain-access-groups</key><array><string>TESTTEAM.com.jombazi.quickreplies.host</string></array>
</dict></plist>
PLIST
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library -O -module-name HermesMobile \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target arm64-apple-ios26.0-simulator test/Host.swift \
  -Xlinker -headerpad -Xlinker 0x1000 \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker "$work/entitlements.plist" -o "$app/Host"
codesign --remove-signature "$app/Host"
plain="$work/Plain.app" # the same app without the add-on, to show what the add-on changes
mkdir "$plain"
cp "$app/Host" "$app/Info.plist" "$plain/"
plutil -replace CFBundleIdentifier -string com.jombazi.quickreplies.plain "$plain/Info.plist"
plutil -replace CFBundleName -string Plain "$plain/Info.plist"
codesign -f -s - "$plain"
python3 patch_ipa.py binary "$app/Host"
codesign -f -s - "$app/Frameworks/QuickReplies.dylib"
codesign -f -s - "$app"
python3 -u test/run.py "$app" "$plain" "$PWD/shots"
