#!/usr/bin/env bash
# Real speech in English and Arabic through the iPhone's code, on this Mac.
set -euo pipefail
out=${1:?Pass a folder for the recordings}
mkdir -p "$out"
say -v '?' | grep -E 'ar_|en_US' || true
arabic=$(say -v '?' | awk '/ar_/ {print $1; exit}')
say -v Samantha -o "$out/english.aiff" 'Buy milk and bread tomorrow morning'
say -v "${arabic:?No Arabic voice}" -o "$out/arabic.aiff" 'اشتري الحليب والخبز غدا في الصباح'
for name in english arabic; do
  afconvert -f m4af -d aac@16000 -c 1 -b 32000 "$out/$name.aiff" "$out/$name.m4a"
  rm "$out/$name.aiff"
done
ls -l "$out"
xcrun swiftc -O -parse-as-library apps/notts/WatchSpeech.swift apps/notts/WatchSpeechTests.swift -o "$RUNNER_TEMP/WatchSpeechTests"
"$RUNNER_TEMP/WatchSpeechTests" "$out/english.m4a" bread "$out/arabic.m4a" الحليب
