#!/usr/bin/env bash
# Builds Veil.app via Xcode and zips it for distribution.
# Unlike run-app.sh this does not launch the app — it is meant for CI/release.
# Usage: Scripts/package-app.sh [version] [arch]
# Without [arch] the build is native; pass x86_64 on an Apple Silicon runner
# to produce the Intel zip (dist/Veil-x86_64.app.zip).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
if [ ! -x Sources/XrayClient/Resources/veil-core ]; then
  echo "Missing veil-core. Run Scripts/fetch-veil-core.sh first." >&2
  exit 1
fi

VERSION="${1:-$(cat "${ROOT}/VERSION")}"
ARCH="${2:-$(uname -m)}"
APP_NAME="Veil"
APP_DIR="${ROOT}/${APP_NAME}.app"
DIST_DIR="${ROOT}/dist"
DERIVED="${ROOT}/.build/xcode"
BUILT_APP="${DERIVED}/Build/Products/Release/${APP_NAME}.app"

ZIP_SUFFIX=""
if [ "${ARCH}" != "$(uname -m)" ]; then
  ZIP_SUFFIX="-${ARCH}"
fi
ZIP_PATH="${DIST_DIR}/${APP_NAME}${ZIP_SUFFIX}.app.zip"

echo "Building ${APP_NAME} ${VERSION} (Release, ${ARCH})..."
xcodebuild \
  -project Veil.xcodeproj \
  -scheme Veil \
  -configuration Release \
  -derivedDataPath "${DERIVED}" \
  -destination "generic/platform=macOS" \
  ARCHS="${ARCH}" \
  ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="${VERSION}" \
  CURRENT_PROJECT_VERSION="${VERSION}" \
  build

rm -rf "${APP_DIR}"
ditto "${BUILT_APP}" "${APP_DIR}"

echo "Zipping..."
mkdir -p "${DIST_DIR}"
rm -f "${ZIP_PATH}"
# ditto preserves bundle structure + resource forks for a valid macOS app zip.
ditto -c -k --keepParent "${APP_DIR}" "${ZIP_PATH}"

echo "Done."
echo "App bundle: ${APP_DIR}"
echo "Zip:        ${ZIP_PATH}"
