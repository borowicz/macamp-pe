#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPEC="$ROOT/SandboxSpike/project.yml"
PROJECT="$ROOT/SandboxSpike/MacAmpSandboxSpike.xcodeproj"
DERIVED_DATA="${DERIVED_DATA:-/tmp/MacAmpSandboxSpikeDerivedData}"
APP="$DERIVED_DATA/Build/Products/Debug/MacAmpSandboxSpike.app"
XPC="$APP/Contents/XPCServices/ResourceProbeService.xpc"
CHILD="$XPC/Contents/MacOS/SandboxProbeChild"
ENTITLEMENT_DIR="$(mktemp -d)"
trap 'rm -rf "$ENTITLEMENT_DIR"' EXIT

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "XcodeGen is required. Install it with: brew install xcodegen" >&2
  exit 127
fi

xcodegen generate --spec "$SPEC" --project "$ROOT/SandboxSpike" --quiet
test -f "$PROJECT/project.pbxproj"

plutil -lint "$ROOT/SandboxSpike/App/App.entitlements"
plutil -lint "$ROOT/SandboxSpike/Service/Info.plist"
plutil -lint "$ROOT/SandboxSpike/Service/Service.entitlements"
plutil -lint "$ROOT/SandboxSpike/Child/Child.entitlements"

xcodebuild -project "$PROJECT" -scheme MacAmpSandboxSpike -configuration Debug -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY="-" build

test -d "$APP"
test -d "$XPC"
test -x "$XPC/Contents/MacOS/ResourceProbeService"
test -x "$CHILD"
/usr/libexec/PlistBuddy -c "Print :CFBundlePackageType" "$XPC/Contents/Info.plist" | grep -qx 'XPC!'
/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$XPC/Contents/Info.plist" | grep -qx 'com.macamp.sandbox-spike.ResourceProbeService'

codesign --verify --deep --strict --verbose=2 "$APP"
codesign --verify --strict --verbose=2 "$XPC"
codesign --verify --strict --verbose=2 "$CHILD"
codesign -d --entitlements :- "$APP" > "$ENTITLEMENT_DIR/app.plist" 2>/dev/null
codesign -d --entitlements :- "$XPC" > "$ENTITLEMENT_DIR/service.plist" 2>/dev/null
codesign -d --entitlements :- "$CHILD" > "$ENTITLEMENT_DIR/child.plist" 2>/dev/null

require_true() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1" | grep -qx true
}
require_absent() {
  if /usr/libexec/PlistBuddy -c "Print :$2" "$1" >/dev/null 2>&1; then
    echo "Unexpected entitlement: $2 in $1" >&2
    exit 1
  fi
}

require_true "$ENTITLEMENT_DIR/app.plist" "com.apple.security.app-sandbox"
require_true "$ENTITLEMENT_DIR/app.plist" "com.apple.security.files.user-selected.read-only"
require_true "$ENTITLEMENT_DIR/app.plist" "com.apple.security.files.bookmarks.app-scope"
require_true "$ENTITLEMENT_DIR/service.plist" "com.apple.security.app-sandbox"
require_absent "$ENTITLEMENT_DIR/service.plist" "com.apple.security.network.client"
require_absent "$ENTITLEMENT_DIR/service.plist" "com.apple.security.network.server"
require_true "$ENTITLEMENT_DIR/child.plist" "com.apple.security.app-sandbox"
require_true "$ENTITLEMENT_DIR/child.plist" "com.apple.security.inherit"

CHILD_KEYS="$(/usr/libexec/PlistBuddy -c Print "$ENTITLEMENT_DIR/child.plist" | awk -F ' = ' '/ = / { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1); print $1 }' | sort)"
EXPECTED_CHILD_KEYS="$(printf '%s\n' "com.apple.security.app-sandbox" "com.apple.security.inherit" | sort)"
if [[ "$CHILD_KEYS" != "$EXPECTED_CHILD_KEYS" ]]; then
  echo "Child must contain only app-sandbox and inherit entitlements." >&2
  printf 'Actual keys:\n%s\n' "$CHILD_KEYS" >&2
  exit 1
fi

echo "App: sandbox + selected read-only + app-scoped bookmarks"
echo "XPC: sandbox enabled; no network client/server entitlement"
echo "Child: sandbox + inherit"
echo
echo "Build and signature checks passed."
echo "Launch with: open \"$APP\""
echo "Runtime bookmark and child-access observations must still be recorded manually in SandboxSpike/README.md."
