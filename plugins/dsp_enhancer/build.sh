#!/bin/bash
# Builds the DSP/Effect Enhancer: build/MacAmp-Enhancer-1.1.zip.
set -euo pipefail

VERSION="1.1"
MIN_MACOS="14.0"
TOOL="dsp_enhancer"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-dsp-enhancer.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Enhancer.macampplugin"
SDK="$(xcrun --show-sdk-path)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -target "arm64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-arm64"
xcrun swiftc -O -target "x86_64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/$TOOL.swift" -o "$WORK/$TOOL-x86_64"
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"
"$WORK/$TOOL" --selftest # a ring as MacAmp makes it, one pass

rm -rf "$PLUGIN"
mkdir -p "$PLUGIN/Contents/MacOS"
cp "$WORK/$TOOL" "$PLUGIN/Contents/MacOS/$TOOL"
# Its own window (window.skin): drawn in FigCraft, exported by skin/build_skin_in_figcraft.py
mkdir -p "$PLUGIN/Contents/Resources"
cp "$DIR/skin/skin.json" "$DIR/skin/skin.png" "$DIR/skin/skin@2x.png" "$DIR/skin/skin@4x.png" "$PLUGIN/Contents/Resources/"
strip -x "$PLUGIN/Contents/MacOS/$TOOL"
cat > "$PLUGIN/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.enhancer</string>
    <key>CFBundleName</key><string>MacAmp Enhancer</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>MacAmpPluginKind</key><string>dsp</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>MacAmp Enhancer $VERSION [dsp_enhancer]</string>
    <key>MacAmpPluginAPI</key><integer>2</integer>
    <key>MacAmpPluginNetwork</key><false/>
    <key>MacAmpPluginRequires</key>
    <array><string>audio.process</string><string>settings.number</string></array>
    <key>MacAmpPluginSettings</key>
    <array>
        <dict>
            <key>key</key><string>power</string>
            <key>title</key><string>Power</string>
            <key>type</key><string>checkbox</string>
            <key>default</key><true/>
        </dict>
        <dict>
            <key>key</key><string>fidelity</string>
            <key>title</key><string>Fidelity</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>30</integer>
        </dict>
        <dict>
            <key>key</key><string>ambience</string>
            <key>title</key><string>Ambience</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>0</integer>
        </dict>
        <dict>
            <key>key</key><string>surround</string>
            <key>title</key><string>3D Surround</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>30</integer>
        </dict>
        <dict>
            <key>key</key><string>boost</string>
            <key>title</key><string>Dynamic Boost</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>20</integer>
        </dict>
        <dict>
            <key>key</key><string>hyperbass</string>
            <key>title</key><string>Hyperbass</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>0</integer>
            <key>max</key><integer>100</integer>
            <key>default</key><integer>40</integer>
        </dict>
        <dict>
            <key>key</key><string>output</string>
            <key>title</key><string>Output</string>
            <key>type</key><string>choice</string>
            <key>default</key><string>Speakers</string>
            <key>choices</key>
            <array><string>Speakers</string><string>Headphones</string></array>
        </dict>
    </array>
</dict>
</plist>
EOF
codesign --force --deep --sign - "$PLUGIN"

"$PLUGIN_CHECK" "$PLUGIN" --script "$DIR/check.jsonl" --fixtures "$ROOT/scripts/fixtures"

ZIP="$ROOT/build/MacAmp-Enhancer-$VERSION.zip"
rm -f "$ZIP"
(cd "$(dirname "$PLUGIN")" && ditto -c -k --norsrc --noextattr --noacl --keepParent "$(basename "$PLUGIN")" "$ZIP")
du -sh "$PLUGIN" "$ZIP"
echo "Built: $ZIP"
