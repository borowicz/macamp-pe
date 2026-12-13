#!/bin/bash
# Builds the General Purpose Sleep Timer example: build/MacAmp-Sleep-Timer-1.2.zip.
set -euo pipefail

VERSION="1.2"
MIN_MACOS="14.0"
TOOL="gen_sleep"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-gen-sleep.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Sleep Timer.macampplugin"
SDK="$(xcrun --show-sdk-path)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -target "arm64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/gen_sleep.swift" -o "$WORK/$TOOL-arm64"
xcrun swiftc -O -target "x86_64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/gen_sleep.swift" -o "$WORK/$TOOL-x86_64"
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"

rm -rf "$PLUGIN"
mkdir -p "$PLUGIN/Contents/MacOS"
cp "$WORK/$TOOL" "$PLUGIN/Contents/MacOS/$TOOL"
strip -x "$PLUGIN/Contents/MacOS/$TOOL"
# Its own window (window.skin): drawn in FigCraft, exported by skin/build_skin_in_figcraft.py
mkdir -p "$PLUGIN/Contents/Resources"
cp "$DIR/skin/skin.json" "$DIR/skin/skin.png" "$DIR/skin/skin@2x.png" "$DIR/skin/skin@4x.png" "$PLUGIN/Contents/Resources/"
cat > "$PLUGIN/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.sleep-timer</string>
    <key>CFBundleName</key><string>MacAmp Sleep Timer</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>MacAmpPluginKind</key><string>general</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>MacAmp Sleep Timer $VERSION [gen_sleep]</string>
    <key>MacAmpPluginAPI</key><integer>2</integer>
    <key>MacAmpPluginNetwork</key><false/>
    <key>MacAmpPluginSettings</key>
    <array>
        <dict>
            <key>key</key><string>timer</string>
            <key>title</key><string>Timer</string>
            <key>type</key><string>choice</string>
            <key>default</key><string>Off</string>
            <key>choices</key>
            <array>
                <string>Off</string>
                <string>15 minutes</string>
                <string>30 minutes</string>
                <string>45 minutes</string>
                <string>60 minutes</string>
                <string>90 minutes</string>
                <string>120 minutes</string>
                <string>At end of current track</string>
            </array>
        </dict>
        <dict>
            <key>key</key><string>action</string>
            <key>title</key><string>Action</string>
            <key>type</key><string>choice</string>
            <key>default</key><string>Stop with fadeout</string>
            <key>choices</key>
            <array>
                <string>Stop with fadeout</string>
                <string>Stop</string>
                <string>Pause</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF
codesign --force --deep --sign - "$PLUGIN"

GEN_SLEEP_SECONDS_PER_MINUTE=1 "$PLUGIN_CHECK" "$PLUGIN" \
    --script "$DIR/check-timer.jsonl" \
    --script "$DIR/check-end.jsonl" \
    --script "$DIR/check-skin.jsonl"

ZIP="$ROOT/build/MacAmp-Sleep-Timer-$VERSION.zip"
rm -f "$ZIP"
(cd "$(dirname "$PLUGIN")" && ditto -c -k --norsrc --noextattr --noacl --keepParent "$(basename "$PLUGIN")" "$ZIP")
du -sh "$PLUGIN" "$ZIP"
echo "Built: $ZIP"
