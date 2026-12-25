#!/usr/bin/env bash
# Compile an app that defines App Intents and add the Metadata.appintents bundle Shortcuts reads.
# Only used for apps with "app_intents": true in app.json; other apps never run this.
# Usage: app_intents.sh <slug> <sdk path> <target triple> <bundle id> <app dir> <work dir> <sources...>
set -euo pipefail
slug=$1; sdk=$2; triple=$3; bundle_id=$4; app=$5; work=$6; shift 6
sources=("$@")
ai="$work/appintents-$slug"
deployment=$(sed -E 's/.*-ios([0-9.]+).*/\1/' <<<"$triple")
# Optional extra compiler flags (e.g. for an app extension), split on spaces.
read -r -a extra_flags <<<"${AI_SWIFTC_FLAGS:-}"
mkdir -p "$ai"
printf '%s' '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","_AssistantIntentsProvider","_GenerativeFunctionExtractable","IntentValueQuery"]' > "$ai/protocols.json"
sdk_name=iphoneos
[[ "$triple" == *simulator* ]] && sdk_name=iphonesimulator
xcrun --sdk "$sdk_name" swiftc -parse-as-library -O -wmo -sdk "$sdk" -target "$triple" -module-name "$slug" \
  -emit-const-values-path "$ai/$slug.swiftconstvalues" \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$ai/protocols.json" \
  -framework AppIntents ${extra_flags[@]+"${extra_flags[@]}"} "${sources[@]}" -o "$app/$slug"
otool -L "$app/$slug" | grep -q AppIntents.framework || { echo "AppIntents.framework is not linked."; exit 1; }
for s in "${sources[@]}"; do printf '%s\n' "$PWD/$s"; done > "$ai/sources.list"
printf '%s\n' "$ai/$slug.swiftconstvalues" > "$ai/constvalues.list"
# Same flags as Bazel's rules_apple (compile-time extraction; the binary path is not read).
xcrun --sdk "$sdk_name" appintentsmetadataprocessor \
  --binary-file "$app/$slug" --module-name "$slug" --output "$app" \
  --sdk-root "$sdk" --platform-family iOS --deployment-target "$deployment" \
  --target-triple "$triple" --compile-time-extraction \
  --xcode-version "$(xcodebuild -version | awk 'NR==2 {print $3}')" \
  --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
  --source-file-list "$ai/sources.list" --swift-const-vals-list "$ai/constvalues.list"
[[ -f "$app/Metadata.appintents/extract.actionsdata" ]] || { echo 'App Intents metadata was not generated.'; exit 1; }
python3 - "$app/Metadata.appintents/extract.actionsdata" <<'PY'
import json, sys
actions = json.load(open(sys.argv[1])).get('actions', {})
print('App Intents actions:', ', '.join(sorted(actions)) or 'none')
sys.exit(0 if actions else 'No App Intents actions found.')
PY
