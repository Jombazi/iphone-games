#!/usr/bin/env bash
set -euo pipefail
umask 077

mode=${1:?Pass signed or unsigned}
slug=${2:?Pass an app folder name}
app_dir="apps/$slug"
bundle_id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["bundle_id"])' "$app_dir/app.json")
# Feather-style signing: keep the app's own bundle ID and sign with the
# profile's application identifier.
if python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("profile_app_identifier") is not True)' "$app_dir/app.json"; then
  export TEST_PROFILE_APP_IDENTIFIER=true
fi
# Optional shared App Group (app + extensions), taken from the profile.
if python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("app_group") is not True)' "$app_dir/app.json"; then
  export USE_APP_GROUP=true
fi
work=$(mktemp -d "${RUNNER_TEMP}/build.XXXXXX")
app="$work/Payload/$slug.app"
mkdir -p "$app" dist
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
widget_min=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("widget_min_ios", "16.1"))' "$app_dir/app.json")
# Opt-in (app.json "min_ios"): compile the app for a newer iOS than 16.0.
app_min=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("min_ios", "16.0"))' "$app_dir/app.json")
app_intents=false
python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("app_intents") is not True)' "$app_dir/app.json" && app_intents=true
watch_test=false
if python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("watch_test") is not True)' "$app_dir/app.json"; then
  [[ "$slug" == notts && "$mode" == unsigned && "${BUILD_NUMBER:-}" == 15 ]] || { echo 'Watch test requires unsigned Notts build 15.'; exit 1; }
  watch_test=true
fi
sources=("$app_dir/App.swift")
test_flag=''
if [[ "$watch_test" == true ]]; then
  sources+=("$app_dir/WatchPins.swift" "$app_dir/WatchPhone.swift" "$app_dir/WatchSpeech.swift")
  test_flag=-DNOTTS_WATCH_TEST
fi
[[ -f "$app_dir/Shared.swift" ]] && sources+=("$app_dir/Shared.swift")
if [[ "$slug" == notts ]]; then
  sources+=("$app_dir/Vault.swift" "$app_dir/Live.swift" "$app_dir/NoteNaming.swift" "$app_dir/Markdown.swift" "$app_dir/RichText.swift" "$app_dir/Editor.swift" "$app_dir/Panels.swift" "$app_dir/Theme.swift" "$app_dir/EditorStyle.swift" "$app_dir/Settings.swift" "$app_dir/Attachment.swift")
fi
if [[ "$app_intents" == true ]]; then
  # Opt-in (app.json "app_intents": true): Shortcuts actions need the metadata Xcode normally generates.
  AI_SWIFTC_FLAGS="${AI_SWIFTC_FLAGS:-} $test_flag" bash scripts/app_intents.sh "$slug" "$sdk" "arm64-apple-ios$app_min" "$bundle_id" "$app" "$work" "${sources[@]}"
else
  if [[ "$slug" == peel ]]; then
    bash "$app_dir/build-codec.sh" "$sdk" arm64-apple-ios16.0 "$work/libPeelWebP.a"
    sources+=("$app_dir/Media.swift" "$app_dir/Editor.swift" "$work/libPeelWebP.a")
    cp "$app_dir/Codec-LICENSE" "$app/Codec-LICENSE.txt"
  fi
  xcrun --sdk iphoneos swiftc -parse-as-library -O -sdk "$sdk" \
    -target "arm64-apple-ios$app_min" ${test_flag:+"$test_flag"} "${sources[@]}" -o "$app/$slug"
fi
xcrun vtool -show-build "$app/$slug"
# Optional WidgetKit extension (Live Activities): apps/<slug>/Widget.swift (+ Shared.swift).
appex=""
if [[ -f "$app_dir/Widget.swift" ]]; then
  appex="$app/PlugIns/Widget.appex"
  mkdir -p "$appex"
  widget_sources=("$app_dir/Widget.swift")
  [[ -f "$app_dir/Shared.swift" ]] && widget_sources+=("$app_dir/Shared.swift")
  if [[ "$app_intents" == true ]]; then
    # Interactive Live Activity buttons (Button(intent:)) need App Intents metadata in the extension too.
    AI_SWIFTC_FLAGS="-application-extension -Xlinker -e -Xlinker _NSExtensionMain $test_flag" \
      bash scripts/app_intents.sh Widget "$sdk" "arm64-apple-ios$widget_min" "$bundle_id.widget" "$appex" "$work" "${widget_sources[@]}"
  else
    xcrun --sdk iphoneos swiftc -parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain -O -sdk "$sdk" \
      -module-name Widget -target arm64-apple-ios$widget_min ${test_flag:+"$test_flag"} "${widget_sources[@]}" -o "$appex/Widget"
  fi
fi
# Optional share extension: apps/<slug>/Share.swift with @objc(ShareViewController).
# Built without -application-extension so it can open the app through the responder chain.
share_appex=""
if [[ -f "$app_dir/Share.swift" ]]; then
  share_appex="$app/PlugIns/Share.appex"
  mkdir -p "$share_appex"
  xcrun --sdk iphoneos swiftc -parse-as-library -Xlinker -e -Xlinker _NSExtensionMain -O -sdk "$sdk" \
    -module-name Share -target arm64-apple-ios$widget_min ${test_flag:+"$test_flag"} "$app_dir/Share.swift" "$app_dir/Shared.swift" -o "$share_appex/Share"
fi

if [[ "$mode" == signed ]]; then
  : "${IOS_P12_BASE64:?Set IOS_P12_BASE64 in repository Actions secrets}"
  : "${IOS_PROFILE_BASE64:?Set IOS_PROFILE_BASE64 in repository Actions secrets}"
  : "${IOS_P12_PASSWORD?Set IOS_P12_PASSWORD in repository Actions secrets}"
  keychain="$work/sign.keychain-db"
  keychain_password=$(openssl rand -hex 24)
  printf '%s' "$IOS_P12_BASE64" | base64 -D > "$work/sign.p12"
  printf '%s' "$IOS_PROFILE_BASE64" | base64 -D > "$app/embedded.mobileprovision"
  security cms -D -i "$app/embedded.mobileprovision" -o "$work/profile.plist"
  security create-keychain -p "$keychain_password" "$keychain"
  security unlock-keychain -p "$keychain_password" "$keychain"
  # Repack only inside this runner; keep the unencrypted key in a pipe.
  openssl3="$(brew --prefix openssl@3)/bin/openssl"
  export RUNNER_P12_PASSWORD
  RUNNER_P12_PASSWORD=$("$openssl3" rand -hex 32)
  "$openssl3" pkcs12 -in "$work/sign.p12" -passin env:IOS_P12_PASSWORD -nokeys -out "$work/certificates.pem"
  "$openssl3" pkcs12 -in "$work/sign.p12" -passin env:IOS_P12_PASSWORD -nocerts -noenc |
    "$openssl3" pkcs12 -export -in "$work/certificates.pem" -inkey /dev/stdin \
      -macalg sha1 -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES \
      -passout env:RUNNER_P12_PASSWORD -out "$work/keychain-import.p12"
  security import "$work/keychain-import.p12" -k "$keychain" -P "$RUNNER_P12_PASSWORD" -T /usr/bin/codesign
  unset RUNNER_P12_PASSWORD
  rm -f "$work/sign.p12" "$work/keychain-import.p12"
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
  # codesign consults the user search list even with an explicit keychain.
  security list-keychains -d user -s "$keychain" "$HOME/Library/Keychains/login.keychain-db"
  identity=$(security find-identity -v -p codesigning "$keychain" | awk '/^[[:space:]]*[0-9]+\)/ && !printed {print $2; printed=1}')
  [[ -n "$identity" ]] || { echo 'No valid code-signing identity in the certificate file.'; exit 1; }
  python3 scripts/prepare_profile.py "$work/profile.plist" "$work/entitlements.plist" "$bundle_id" "$identity"
fi
app_group=""
if [[ "$mode" == signed && "${USE_APP_GROUP:-}" == true ]]; then
  app_group=$(python3 -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb"))["com.apple.security.application-groups"][0])' "$work/entitlements.plist")
fi

builds=("${BUILD_NUMBER:-1}")
if [[ "$mode" == signed ]]; then
  # Live build on the install page + 1 (shared by GitHub Actions and Codemagic).
  builds=("$(python3 -B scripts/next_build.py "$bundle_id")")
fi

icon_plist=""
if [[ -d "$app_dir/Assets.xcassets" ]]; then
  icon_plist="$work/asset-info.plist"
  xcrun --sdk iphoneos actool "$app_dir/Assets.xcassets" --compile "$app" \
    --platform iphoneos --target-device iphone --minimum-deployment-target 16.0 \
    --app-icon AppIcon --output-partial-info-plist "$icon_plist" --warnings --errors
fi

for build in "${builds[@]}"; do
  # Optional "version" in app.json, e.g. 4.1. Without it, build 4 is version 4.0.
  version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version", sys.argv[2] + ".0"))' "$app_dir/app.json" "$build")
  python3 - "$app/Info.plist" "$bundle_id" "$version" "$build" "$slug" "$app_dir/app.json" "$icon_plist" "$appex" "$widget_min" "$share_appex" "$app_group" <<'PY'
import json
import plistlib
import sys

output, bundle, version, build, slug, config, icon_plist, appex, widget_min, share_appex, app_group = sys.argv[1:]
with open(config) as file:
    app_config = json.load(file)
title = app_config['title']
info = {
    'CFBundleIdentifier': bundle,
    'CFBundleExecutable': slug,
    'CFBundleDisplayName': title,
    'CFBundleName': title,
    'CFBundleInfoDictionaryVersion': '6.0',
    'CFBundlePackageType': 'APPL',
    'CFBundleShortVersionString': version,
    'CFBundleVersion': build,
    'CFBundleSupportedPlatforms': ['iPhoneOS'],
    'MinimumOSVersion': app_config.get('min_ios', '16.0'),
    'LSRequiresIPhoneOS': True,
    'UIDeviceFamily': [1],
    'UILaunchScreen': {},
}
if app_config.get('interface_style'):
    info['UIUserInterfaceStyle'] = app_config['interface_style']  # also colours the launch screen
if app_config.get('camera_usage'):
    info['NSCameraUsageDescription'] = app_config['camera_usage']
for name, key in (('microphone_usage', 'NSMicrophoneUsageDescription'), ('speech_usage', 'NSSpeechRecognitionUsageDescription')):
    if app_config.get(name):
        info[key] = app_config[name]
if icon_plist:
    with open(icon_plist, 'rb') as file:
        icon_info = plistlib.load(file)['CFBundleIcons']
    if icon_info['CFBundlePrimaryIcon']['CFBundleIconName'] != 'AppIcon':
        sys.exit('Unexpected primary app icon.')
    info['CFBundleIcons'] = icon_info
if app_group:
    info['AppGroup'] = app_group
if app_config.get('url_schemes'):
    info['CFBundleURLTypes'] = [{'CFBundleURLName': bundle, 'CFBundleURLSchemes': app_config['url_schemes']}]
if appex:
    info['NSSupportsLiveActivities'] = True
    if widget_min != '16.1':
        info['MinimumOSVersion'] = widget_min  # don't install where the extension can't load
    widget = {key: info[key] for key in ('CFBundleInfoDictionaryVersion', 'CFBundleShortVersionString',
                                         'CFBundleVersion', 'CFBundleSupportedPlatforms', 'UIDeviceFamily')}
    widget.update({
        'CFBundleIdentifier': bundle + '.widget',
        'CFBundleExecutable': 'Widget',
        'CFBundleName': 'Widget',
        'CFBundleDisplayName': title,
        'CFBundlePackageType': 'XPC!',
        'MinimumOSVersion': widget_min,
        'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension'},
    })
    if app_group:
        widget['AppGroup'] = app_group
    with open(appex + '/Info.plist', 'wb') as file:
        plistlib.dump(widget, file)
if share_appex:
    share = {key: info[key] for key in ('CFBundleInfoDictionaryVersion', 'CFBundleShortVersionString',
                                        'CFBundleVersion', 'CFBundleSupportedPlatforms', 'UIDeviceFamily')}
    share.update({
        'CFBundleIdentifier': bundle + '.share',
        'CFBundleExecutable': 'Share',
        'CFBundleName': 'Share',
        'CFBundleDisplayName': title,
        'CFBundlePackageType': 'XPC!',
        'MinimumOSVersion': widget_min,
        'NSExtension': {
            'NSExtensionPointIdentifier': 'com.apple.share-services',
            'NSExtensionPrincipalClass': 'ShareViewController',
            'NSExtensionAttributes': {'NSExtensionActivationRule': app_config.get('share_activation', {
                'NSExtensionActivationSupportsText': True,
                'NSExtensionActivationSupportsWebURLWithMaxCount': 1,
                'NSExtensionActivationSupportsImageWithMaxCount': 1,
            })},
        },
    })
    if app_group:
        share['AppGroup'] = app_group
    with open(share_appex + '/Info.plist', 'wb') as file:
        plistlib.dump(share, file)
with open(output, 'wb') as file:
    plistlib.dump(info, file)
PY
  if [[ "$mode" == signed ]]; then
    for extension in "$appex" "$share_appex"; do
      [[ -n "$extension" ]] || continue
      # Feather-style: extensions use the same profile and signing entitlements.
      cp "$app/embedded.mobileprovision" "$extension/embedded.mobileprovision"
      codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
        --entitlements "$work/entitlements.plist" --generate-entitlement-der "$extension"
    done
    codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
      --entitlements "$work/entitlements.plist" --generate-entitlement-der "$app"
    codesign --verify --strict --deep "$app"
  else
    # Clear any linker-generated local signature; Feather will sign the app.
    if codesign -d "$app/$slug" >/dev/null 2>&1; then
      codesign --remove-signature "$app/$slug"
    fi
    if [[ -n "$appex" ]] && codesign -d "$appex/Widget" >/dev/null 2>&1; then
      codesign --remove-signature "$appex/Widget"
    fi
    if [[ -n "$share_appex" ]] && codesign -d "$share_appex/Share" >/dev/null 2>&1; then
      codesign --remove-signature "$share_appex/Share"
    fi
  fi
  if [[ "$watch_test" == true ]]; then
    bash scripts/build-notts-watch.sh "$app" "$work"
  fi
  dest="$PWD/dist/$slug-v$version.ipa"
  (cd "$work" && zip -qr "$dest" Payload)
  unzip -tq "$dest"
done
