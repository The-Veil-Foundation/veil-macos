#!/usr/bin/env bash
# Builds the Rust veil-core binary from ../veil-core and installs it into
# Sources/XrayClient/Resources/veil-core.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE_REPO="${VEIL_CORE_DIR:-${ROOT}/../veil-core}"
DEST="${ROOT}/Sources/XrayClient/Resources/veil-core"

if [ ! -f "${CORE_REPO}/Cargo.toml" ]; then
  echo "ERROR: veil-core repository not found at ${CORE_REPO}" >&2
  exit 1
fi

ARCH="${TARGET_ARCH:-$(uname -m)}"
case "${ARCH}" in
  arm64|aarch64)  TARGET="aarch64-apple-darwin" ;;
  x86_64|amd64) TARGET="x86_64-apple-darwin" ;;
  *) echo "Unsupported architecture: ${ARCH}" >&2; exit 1 ;;
esac

if command -v rustup >/dev/null && ! rustup target list --installed | grep -Fxq "${TARGET}"; then
  rustup target add "${TARGET}"
fi
echo "Building veil-core (${TARGET}) from ${CORE_REPO}..."
(cd "${CORE_REPO}" && cargo build --locked --release --target "${TARGET}" -p rv-desktop --bin veil-core)
cp "${CORE_REPO}/target/${TARGET}/release/veil-core" "${DEST}"
chmod +x "${DEST}"
echo "Installed veil-core -> ${DEST}"
if [ "${ARCH}" = "$(uname -m)" ]; then
  "${DEST}" version
fi
