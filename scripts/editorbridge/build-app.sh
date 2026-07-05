#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONFIGURATION="${CONFIGURATION:-debug}"
APP_DIR="$ROOT/.build/editorbridge/EditorBridge.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

cd "$ROOT"
swift build --product editorbridge-app --configuration "$CONFIGURATION"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
cp ".build/$CONFIGURATION/editorbridge-app" "$MACOS_DIR/EditorBridge"

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>EditorBridge</string>
  <key>CFBundleIdentifier</key>
  <string>dev.piswift.editorbridge</string>
  <key>CFBundleName</key>
  <string>EditorBridge</string>
  <key>CFBundleDisplayName</key>
  <string>EditorBridge</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>EditorBridge controls supported text editors for user-requested automation.</string>
  <key>NSAccessibilityUsageDescription</key>
  <string>EditorBridge reads and edits supported text editor buffers via Accessibility.</string>
</dict>
</plist>
PLIST

echo "$APP_DIR"
