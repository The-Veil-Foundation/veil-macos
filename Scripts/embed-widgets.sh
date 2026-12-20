#!/usr/bin/env bash
# Embeds VeilWidgets.appex inside an assembled Veil.app bundle, generates
# AppIntents metadata for interactive desktop widget buttons, and ad-hoc signs
# the extension with its App Sandbox entitlements.
#
# Usage: Scripts/embed-widgets.sh <app_dir> <bin_path> <version> [arch]
set -euo pipefail

APP_DIR="$1"
BIN_PATH="$2"
VERSION="$3"
ARCH="${4:-$(uname -m)}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WIDGET_BIN="${BIN_PATH}/VeilWidgets"
if [ ! -f "${WIDGET_BIN}" ]; then
  echo "Warning: ${WIDGET_BIN} not found; skipping widget extension." >&2
  exit 0
fi

MIN_MACOS="14.0"
APPEX_DIR="${APP_DIR}/Contents/PlugIns/VeilWidgets.appex"
rm -rf "${APPEX_DIR}"
mkdir -p "${APPEX_DIR}/Contents/MacOS" "${APPEX_DIR}/Contents/Resources"

cp "${WIDGET_BIN}" "${APPEX_DIR}/Contents/MacOS/VeilWidgets"

# Stamp the active SDK so macOS 26 renders Liquid Glass widgets rather than
# falling back to legacy macOS 15 styling.
SDK="$(xcrun --show-sdk-version 2>/dev/null || true)"
if [ -n "${SDK}" ]; then
  xcrun vtool -set-build-version macos "${MIN_MACOS}" "${SDK}" -replace \
    -output "${APPEX_DIR}/Contents/MacOS/VeilWidgets" \
    "${APPEX_DIR}/Contents/MacOS/VeilWidgets" >/dev/null 2>&1 || true
fi

cat > "${APPEX_DIR}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>Veil Widgets</string>
  <key>CFBundleExecutable</key><string>VeilWidgets</string>
  <key>CFBundleIdentifier</key><string>org.veil.app.widgets</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>VeilWidgets</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>MacOSX</string>
  </array>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>DTPlatformName</key><string>macosx</string>
  <key>DTSDKName</key><string>macosx${SDK:-26.0}</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
  </dict>
</dict>
</plist>
PLIST

# Extract AppIntents metadata so interactive Button(intent:) works on desktop
# widgets without requiring an Xcode project build.
if PROCESSOR="$(xcrun --find appintentsmetadataprocessor 2>/dev/null)"; then
  SDK_ROOT="$(xcrun --show-sdk-path 2>/dev/null || true)"
  TOOLCHAIN_DIR="$(cd "$(dirname "${PROCESSOR}")/../.." && pwd)"
  XCODE_VER="$(xcodebuild -version 2>/dev/null | awk '/Build version/{print $3}' || echo "16A1")"
  TMP_LISTS="$(mktemp -d)"
  trap 'rm -rf "${TMP_LISTS}"' EXIT

  find "${ROOT}/Sources/VeilWidgets" -name '*.swift' | sort > "${TMP_LISTS}/sources.txt"
  find "${ROOT}/.build" -path "*VeilWidgets*" -name '*.swiftconstvalues' 2>/dev/null | sort > "${TMP_LISTS}/constvals.txt"

  if [ -s "${TMP_LISTS}/sources.txt" ] && [ -s "${TMP_LISTS}/constvals.txt" ] && [ -n "${SDK_ROOT}" ]; then
    "${PROCESSOR}" \
      --output "${APPEX_DIR}/Contents/Resources" \
      --toolchain-dir "${TOOLCHAIN_DIR}" \
      --module-name VeilWidgets \
      --sdk-root "${SDK_ROOT}" \
      --xcode-version "${XCODE_VER}" \
      --platform-family macOS \
      --deployment-target "${MIN_MACOS}" \
      --target-triple "${ARCH}-apple-macos${MIN_MACOS}" \
      --source-file-list "${TMP_LISTS}/sources.txt" \
      --swift-const-vals-list "${TMP_LISTS}/constvals.txt" \
      --force \
      --quiet-warnings >/dev/null 2>&1 || true
    # Mirror AppIntents metadata onto the host bundle so macOS linkd marks
    # `org.veil.app` link-enabled and chronod can resolve widget intents.
    if [ -d "${APPEX_DIR}/Contents/Resources/Metadata.appintents" ]; then
      rm -rf "${APP_DIR}/Contents/Resources/Metadata.appintents"
      cp -R "${APPEX_DIR}/Contents/Resources/Metadata.appintents" "${APP_DIR}/Contents/Resources/"
    fi
  fi
fi

# Sign the extension with its required App Sandbox entitlements. The parent
# script must NOT pass `--deep` when signing Veil.app afterward or it would
# strip these entitlements.
SIGN_ID="${VEIL_SIGN_IDENTITY:--}"
codesign --force --sign "${SIGN_ID}" --timestamp=none \
  --entitlements "${ROOT}/Resources/VeilWidgets.entitlements" \
  "${APPEX_DIR}" 2>/dev/null || true
