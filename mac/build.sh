#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
origin=$(python3 deploy/setup.py --client-origin)
out=output/native
app="$out/随口记.app"
res="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$res" "$out/Voice.iconset"
cp mac/Info.plist "$app/Contents/Info.plist"
plutil -insert VoiceListURL -string "$origin/voice-list/" "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" web/icon-512.png --out "$out/Voice.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((2*size))" "$((2*size))" web/icon-512.png --out "$out/Voice.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$out/Voice.iconset" -o "$res/Voice.icns"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -O mac/*.swift -o "$app/Contents/MacOS/VoiceList"
widget="$app/Contents/PlugIns/VoiceListWidget.appex"
mkdir -p "$widget/Contents/MacOS"
cp mac/Widget/Info.plist "$widget/Contents/Info.plist"
plutil -lint "$widget/Contents/Info.plist" mac/Widget/Widget.entitlements
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -O -parse-as-library -application-extension \
    -Xlinker -e -Xlinker _NSExtensionMain mac/Snapshot.swift mac/Widget/*.swift -o "$widget/Contents/MacOS/VoiceListWidget"
codesign -s - --options runtime --entitlements mac/Widget/Widget.entitlements --force "$widget"
codesign -s - --force "$app"
codesign --verify --strict --deep --verbose "$app"
