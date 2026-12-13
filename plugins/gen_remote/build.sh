#!/bin/bash
# Builds the General Purpose Remote plug-in: build/MacAmp-Remote-1.2.zip.
set -euo pipefail

VERSION="1.2"
MIN_MACOS="14.0"
TOOL="gen_remote"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
PLUGIN_CHECK="${MACAMP_PLUGIN_CHECK:-$DIR/../tools/plugin-check}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/macamp-gen-remote.XXXXXX")"
PLUGIN="$ROOT/build/plugins/MacAmp Remote.macampplugin"
SDK="$(xcrun --show-sdk-path)"
trap 'rm -rf "$WORK"' EXIT

xcrun swiftc -O -target "arm64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/gen_remote.swift" -o "$WORK/$TOOL-arm64"
xcrun swiftc -O -target "x86_64-apple-macos$MIN_MACOS" -sdk "$SDK" "$DIR/gen_remote.swift" -o "$WORK/$TOOL-x86_64"
lipo -create "$WORK/$TOOL-arm64" "$WORK/$TOOL-x86_64" -output "$WORK/$TOOL"
"$WORK/$TOOL" --selftest # HTTP parsing, access code, local addresses, commands, QR read back

rm -rf "$PLUGIN"
mkdir -p "$PLUGIN/Contents/MacOS" "$PLUGIN/Contents/Resources"
cp "$WORK/$TOOL" "$PLUGIN/Contents/MacOS/$TOOL"
strip -x "$PLUGIN/Contents/MacOS/$TOOL"
cp "$DIR/remote.html" "$PLUGIN/Contents/Resources/remote.html"
cat > "$PLUGIN/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.macamp.plugin.remote</string>
    <key>CFBundleName</key><string>MacAmp Remote</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>MacAmpPluginKind</key><string>general</string>
    <key>MacAmpPluginTool</key><string>$TOOL</string>
    <key>MacAmpPluginTitle</key><string>MacAmp Remote $VERSION [gen_remote]</string>
    <key>MacAmpPluginAPI</key><integer>2</integer>
    <key>MacAmpPluginNetwork</key><true/>
    <key>MacAmpPluginRequires</key>
    <array><string>player.options</string><string>player.eq</string><string>playlist.read</string><string>skin.colors</string><string>settings.number</string><string>settings.qr</string><string>track.metadata</string></array>
    <key>MacAmpPluginSettings</key>
    <array>
        <dict>
            <key>key</key><string>port</string>
            <key>title</key><string>Port</string>
            <key>type</key><string>number</string>
            <key>min</key><integer>1024</integer>
            <key>max</key><integer>65535</integer>
            <key>default</key><integer>8095</integer>
        </dict>
        <dict>
            <key>key</key><string>link</string>
            <key>title</key><string>Open on a phone or a computer on this network:</string>
            <key>type</key><string>qr</string>
            <key>default</key><string></string>
        </dict>
        <dict>
            <key>key</key><string>access</string>
            <key>title</key><string>Access</string>
            <key>type</key><string>choice</string>
            <key>default</key><string>Control</string>
            <key>choices</key>
            <array><string>Control</string><string>View only</string></array>
        </dict>
        <dict>
            <key>key</key><string>codeMode</string>
            <key>title</key><string>Access code</string>
            <key>type</key><string>choice</string>
            <key>default</key><string>Keep the same</string>
            <key>choices</key>
            <array><string>Keep the same</string><string>New on each start</string><string>No code</string></array>
        </dict>
        <dict>
            <key>key</key><string>code</string>
            <key>title</key><string>Code (empty: make a new one)</string>
            <key>type</key><string>text</string>
            <key>default</key><string></string>
        </dict>
        <dict>
            <key>key</key><string>tailscale</string>
            <key>title</key><string>Allow Tailscale (your devices, from anywhere)</string>
            <key>type</key><string>checkbox</string>
            <key>default</key><false/>
        </dict>
        <dict>
            <key>key</key><string>tailscaleLink</string>
            <key>title</key><string>Open with Tailscale on:</string>
            <key>type</key><string>qr</string>
            <key>default</key><string></string>
        </dict>
        <dict>
            <key>key</key><string>skinColors</string>
            <key>title</key><string>Match skin colors</string>
            <key>type</key><string>checkbox</string>
            <key>default</key><true/>
        </dict>
    </array>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$PLUGIN"

"$PLUGIN_CHECK" "$PLUGIN" --script "$DIR/check.jsonl" --script "$DIR/check-newcode.jsonl"

ZIP="$ROOT/build/MacAmp-Remote-$VERSION.zip"
rm -f "$ZIP"
(cd "$(dirname "$PLUGIN")" && ditto -c -k --norsrc --noextattr --noacl --keepParent "$(basename "$PLUGIN")" "$ZIP")
du -sh "$PLUGIN" "$ZIP"
echo "Built: $ZIP"
