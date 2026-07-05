#!/usr/bin/env bash
set -euo pipefail

CONFIGURATION="${CONFIGURATION:-debug}"
PRODUCT_NAME="EditorBridgePiSwiftToolPlugin"
BUNDLE_NAME="EditorBridgePiSwiftTools.bundle"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
INTEGRATION_DIR="${ROOT}/Integrations/PiSwiftPlugin"
OUTPUT_ROOT="${ROOT}/.build/editorbridge"
BUNDLE_ROOT="${OUTPUT_ROOT}/${BUNDLE_NAME}"
CONTENTS_DIR="${BUNDLE_ROOT}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"

swift build --package-path "${INTEGRATION_DIR}" --disable-automatic-resolution --product "${PRODUCT_NAME}" --configuration "${CONFIGURATION}"
BIN_DIR="$(swift build --package-path "${INTEGRATION_DIR}" --disable-automatic-resolution --show-bin-path --configuration "${CONFIGURATION}")"
DYLIB="${BIN_DIR}/lib${PRODUCT_NAME}.dylib"

if [[ ! -f "${DYLIB}" ]]; then
  echo "Could not find ${DYLIB}" >&2
  exit 1
fi

mkdir -p "${MACOS_DIR}"
cp "${DYLIB}" "${MACOS_DIR}/${PRODUCT_NAME}"

cat > "${CONTENTS_DIR}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${PRODUCT_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>dev.piswift.editorbridge.tools</string>
  <key>CFBundleName</key>
  <string>EditorBridgePiSwiftTools</string>
  <key>CFBundlePackageType</key>
  <string>BNDL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>NSPrincipalClass</key>
  <string>EditorBridgePiSwiftToolPlugin</string>
</dict>
</plist>
PLIST

if [[ "${1:-}" == "--install" ]]; then
  INSTALL_DIR="${HOME}/.pi/agent/tools"
  mkdir -p "${INSTALL_DIR}"
  ditto "${BUNDLE_ROOT}" "${INSTALL_DIR}/${BUNDLE_NAME}"
  echo "Installed ${INSTALL_DIR}/${BUNDLE_NAME}"
else
  echo "Built ${BUNDLE_ROOT}"
fi
