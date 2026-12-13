#!/bin/bash
# Builds the General Purpose Radio Recorder: build/MacAmp-Radio-Recorder-1.2.zip.
set -euo pipefail

VERSION="1.2"
MIN_MACOS="14.0"
TOOL="gen_record"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-gen-record.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Radio Recorder.macampplugin"
SDK="$(xcrun --show-sdk-path)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -target "arm64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/gen_record.swift" -o "$WORK/$TOOL-arm64"
xcrun swiftc -O -target "x86_64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/gen_record.swift" -o "$WORK/$TOOL-x86_64"
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"
"$WORK/$TOOL" --selftest # the window's display wording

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
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.recorder</string>
    <key>CFBundleName</key><string>MacAmp Radio Recorder</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>MacAmpPluginKind</key><string>general</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>MacAmp Radio Recorder $VERSION [gen_record]</string>
    <key>MacAmpPluginAPI</key><integer>2</integer>
    <key>MacAmpPluginNetwork</key><true/>
    <!-- Most stations stream over plain http, which App Transport Security blocks by default -->
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
    <key>MacAmpPluginRequires</key>
    <array><string>settings</string><string>track.stream-url</string><string>track.metadata</string></array>
    <key>MacAmpPluginSettings</key>
    <array>
        <dict>
            <key>key</key><string>record</string>
            <key>title</key><string>Record the radio station playing</string>
            <key>type</key><string>checkbox</string>
            <key>default</key><true/>
        </dict>
        <dict>
            <key>key</key><string>folder</string>
            <key>title</key><string>Save to folder</string>
            <key>type</key><string>text</string>
            <key>default</key><string>~/Music/MacAmp Radio</string>
        </dict>
        <dict>
            <key>key</key><string>split</string>
            <key>title</key><string>A file for each song (by the station's titles)</string>
            <key>type</key><string>checkbox</string>
            <key>default</key><true/>
        </dict>
    </array>
</dict>
</plist>
EOF
codesign --force --deep --sign - "$PLUGIN"

"$PLUGIN_CHECK" "$PLUGIN" --script "$DIR/check.jsonl" --script "$DIR/check-skin.jsonl"

ZIP="$ROOT/build/MacAmp-Radio-Recorder-$VERSION.zip"
rm -f "$ZIP"
(cd "$(dirname "$PLUGIN")" && ditto -c -k --norsrc --noextattr --noacl --keepParent "$(basename "$PLUGIN")" "$ZIP")
du -sh "$PLUGIN" "$ZIP"
echo "Built: $ZIP"
