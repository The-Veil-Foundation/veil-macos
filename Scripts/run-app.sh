#!/usr/bin/env bash
# Builds Veil.app via Xcode and launches it.
# Usage: Scripts/run-app.sh [debug|release]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
if [ ! -x Sources/Veil/Resources/veil-core ]; then
  echo "Missing veil-core. Run Scripts/fetch-veil-core.sh first." >&2
  exit 1
fi

# Prefer the released Xcode over a beta seed left selected by `xcode-select`.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

RAW_CONFIG="${1:-release}"
case "$(echo "${RAW_CONFIG}" | tr '[:upper:]' '[:lower:]')" in
  debug)   CONFIG="Debug" ;;
  release) CONFIG="Release" ;;
  *)
    echo "Usage: Scripts/run-app.sh [debug|release] (got '${RAW_CONFIG}')" >&2
    exit 1
    ;;
esac

APP_NAME="Veil"
APP_DIR="${ROOT}/${APP_NAME}.app"
DERIVED="${ROOT}/.build/xcode"
BUILT_APP="${DERIVED}/Build/Products/${CONFIG}/${APP_NAME}.app"

echo "Building ${APP_NAME} (${CONFIG})..."
xcodebuild \
  -project Veil.xcodeproj \
  -scheme Veil \
  -configuration "${CONFIG}" \
  -derivedDataPath "${DERIVED}" \
  -destination "platform=macOS" \
  build

# `open` on a bundle that is already running only activates the old process,
# so quit any running copy before replacing the bundle.
if pgrep -f "${APP_DIR}/Contents/MacOS/${APP_NAME}" >/dev/null 2>&1; then
  echo "Quitting the running ${APP_NAME}..."
  # Ask politely first: a plain SIGTERM skips applicationWillTerminate, which
  # is where the tunnel is torn down, and would leave routes behind.
  osascript -e "tell application id \"org.veil.app\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 25); do
    pgrep -f "${APP_DIR}/Contents/MacOS/${APP_NAME}" >/dev/null 2>&1 || break
    sleep 0.2
  done
  pkill -f "${APP_DIR}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true
  for _ in $(seq 1 30); do
    pgrep -f "${APP_DIR}/Contents/MacOS/${APP_NAME}" >/dev/null 2>&1 || break
    sleep 0.2
  done
fi

rm -rf "${APP_DIR}"
ditto "${BUILT_APP}" "${APP_DIR}"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${APP_DIR}" >/dev/null 2>&1 || true
if [ -d "${APP_DIR}/Contents/PlugIns/VeilWidgets.appex" ]; then
  pluginkit -a "${APP_DIR}/Contents/PlugIns/VeilWidgets.appex" >/dev/null 2>&1 || true
  pluginkit -e use -i org.veil.app.widgets >/dev/null 2>&1 || true
fi

echo "Launching ${APP_NAME}.app..."
open "${APP_DIR}"
echo "Done. App bundle at: ${APP_DIR}"
