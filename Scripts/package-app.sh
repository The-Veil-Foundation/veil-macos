#!/usr/bin/env bash
# Builds Veil and packages it into a macOS .app bundle, then zips it.
# Unlike run-app.sh this does not launch the app — it is meant for CI/release.
# Usage: Scripts/package-app.sh [version] [arch]
# Without [arch] the build is native; pass x86_64 on an Apple Silicon runner
# to produce the Intel zip. The x86_64 archive is named Veil-x86_64.app.zip so
# it cannot be confused with the Apple Silicon Veil.app.zip.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
if [ ! -x Sources/XrayClient/Resources/veil-core ]; then
  echo "Missing veil-core. Run Scripts/fetch-veil-core.sh first." >&2
  exit 1
fi

VERSION="${1:-$(cat "${ROOT}/VERSION")}"
ARCH="${2:-}"
CONFIG="release"
BUILD_NAME="XrayClient"      # SPM product (binary) name
APP_NAME="Veil"             # user-facing app + bundle name
APP_DIR="${ROOT}/${APP_NAME}.app"
DIST_DIR="${ROOT}/dist"
ZIP_SUFFIX=""
if [ -n "${ARCH}" ] && [ "${ARCH}" != "$(uname -m)" ]; then
  ZIP_SUFFIX="-${ARCH}"
fi
ZIP_PATH="${DIST_DIR}/${APP_NAME}${ZIP_SUFFIX}.app.zip"

# Always non-empty (`-c` is in it), so the array expands safely under `set -u`.
SWIFT_ARGS=(-c "${CONFIG}")
if [ -n "${ARCH}" ]; then
  SWIFT_ARGS+=(--arch "${ARCH}")
fi

echo "Building (${CONFIG}${ARCH:+, ${ARCH}})..."
swift build "${SWIFT_ARGS[@]}"

BIN_PATH="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)"

MIN_MACOS="14.0"

# Stamp the SDK the app was actually compiled against.
#
# macOS decides whether an app gets the current look (Liquid Glass) or the
# legacy one from the SDK version recorded in the executable's LC_BUILD_VERSION.
# SwiftPM under Xcode 27 records the *deployment target* there (14.0), so the
# packaged app came out looking like a macOS 15 app no matter which Xcode built
# it. `vtool` rewrites that field; the minimum stays where it was, so the app
# still runs on macOS 14.
stamp_sdk_version() {
  local binary="$1"
  local sdk
  sdk="$(xcrun --show-sdk-version 2>/dev/null || true)"
  [ -n "${sdk}" ] || return 0
  xcrun vtool -set-build-version macos "${MIN_MACOS}" "${sdk}" -replace \
    -output "${binary}" "${binary}" >/dev/null 2>&1 || true
}

echo "Assembling ${APP_NAME}.app (version ${VERSION})..."
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources"

# Executable (renamed to the user-facing app name).
cp "${BIN_PATH}/${BUILD_NAME}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
stamp_sdk_version "${APP_DIR}/Contents/MacOS/${APP_NAME}"

# SwiftPM bundles Veil Core and the localizations.
BUNDLE="${BIN_PATH}/${BUILD_NAME}_${BUILD_NAME}.bundle"
if [ -d "${BUNDLE}" ]; then
  cp -R "${BUNDLE}" "${APP_DIR}/Contents/Resources/"
fi

# Privileged helper payload. Nothing here runs until the user installs it from
# Settings, which copies it to a root-owned directory after one admin prompt.
HELPER_DIR="${APP_DIR}/Contents/Library/VeilHelper"
mkdir -p "${HELPER_DIR}"
cp "${BIN_PATH}/VeilHelper" "${HELPER_DIR}/VeilHelper"
stamp_sdk_version "${HELPER_DIR}/VeilHelper"
# The routing core runs as root when the native TUN inbound is used, so the
# helper gets its own copy: root must not execute a binary inside a bundle the
# user can write to.
cp "${ROOT}/Sources/XrayClient/Resources/veil-core" "${HELPER_DIR}/veil-core"
cp "${ROOT}/Scripts/install-daemon.sh" "${HELPER_DIR}/install-daemon.sh"
cp "${ROOT}/Scripts/uninstall-daemon.sh" "${HELPER_DIR}/uninstall-daemon.sh"
chmod +x "${HELPER_DIR}"/* 2>/dev/null || true

# App icon, if present.
ICON_LINE=""
if [ -f "${ROOT}/Resources/AppIcon.icns" ]; then
  cp "${ROOT}/Resources/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"
  ICON_LINE="  <key>CFBundleIconFile</key><string>AppIcon</string>"
fi
# The Liquid Glass icon, compiled from Resources/AppIcon.icon by make-icon.sh.
if [ -f "${ROOT}/Resources/Assets.car" ]; then
  cp "${ROOT}/Resources/Assets.car" "${APP_DIR}/Contents/Resources/Assets.car"
  ICON_LINE="${ICON_LINE}
  <key>CFBundleIconName</key><string>AppIcon</string>"
fi

GIT_COMMIT="$(git rev-parse --short=8 HEAD 2>/dev/null || echo "${VERSION}")"

# Info.plist (LSUIElement=false so it shows in the Dock with a window)
cat > "${APP_DIR}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>org.veil.app</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>VeilGitCommit</key><string>${GIT_COMMIT}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>MacOSX</string>
  </array>
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
${ICON_LINE}
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCameraUsageDescription</key><string>Veil uses the camera to scan server QR codes.</string>
  <key>LSUIElement</key><false/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>org.veil.app</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>veil</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Embed the macOS Desktop WidgetKit extension (signed with App Sandbox).
"${ROOT}/Scripts/embed-widgets.sh" "${APP_DIR}" "${BIN_PATH}" "${VERSION}" "${ARCH:-$(uname -m)}"

# Sign inside-out without `--deep` so VeilWidgets.appex keeps its sandbox
# entitlements intact.
for bin in "${HELPER_DIR}/VeilHelper" "${HELPER_DIR}/veil-core"; do
  [ -f "${bin}" ] && codesign --force --sign - --timestamp=none "${bin}" 2>/dev/null || true
done
codesign --force --sign - --timestamp=none "${APP_DIR}" 2>/dev/null || true

echo "Zipping..."
mkdir -p "${DIST_DIR}"
rm -f "${ZIP_PATH}"
# ditto preserves bundle structure + resource forks for a valid macOS app zip.
ditto -c -k --keepParent "${APP_DIR}" "${ZIP_PATH}"

echo "Done."
echo "App bundle: ${APP_DIR}"
echo "Zip:        ${ZIP_PATH}"
