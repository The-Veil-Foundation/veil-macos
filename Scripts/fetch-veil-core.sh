#!/usr/bin/env bash
# Build the pinned source until a release includes the native macOS commands.
# VEIL_CORE_VERSION explicitly selects a checksum-verified release instead.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VEIL_CORE_VERSION:-}"
REVISION="c49463db3aee3bf496ae57bf0e93ae7e752a4aea"
REPO="${VEIL_CORE_REPO:-The-Veil-Foundation/veil-core}"
ARCH="${TARGET_ARCH:-$(uname -m)}"

case "${ARCH}" in
  arm64|aarch64) ASSET="veil-core-darwin-arm64" ;;
  x86_64|amd64)  ASSET="veil-core-darwin-x86_64" ;;
  *)
    echo "Unsupported architecture: ${ARCH}" >&2
    exit 1
    ;;
esac

BASE_URL="https://github.com/${REPO}/releases/download/v${VERSION}"
DEST="${ROOT}/Sources/XrayClient/Resources/veil-core"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

if [ -z "${VERSION}" ]; then
  echo "Building veil-core from ${REPO} at ${REVISION}"
  git init -q "${TMP_DIR}"
  git -C "${TMP_DIR}" fetch --no-tags --depth=1 "https://github.com/${REPO}.git" "${REVISION}"
  git -C "${TMP_DIR}" checkout --quiet --detach "${REVISION}"
  test "$(git -C "${TMP_DIR}" rev-parse HEAD)" = "${REVISION}"
  VEIL_CORE_DIR="${TMP_DIR}" "${ROOT}/Scripts/build-veil-core.sh"
  exit 0
fi

echo "Fetching ${ASSET} (v${VERSION}) from ${REPO}..."
curl -fsSL "${BASE_URL}/${ASSET}" -o "${TMP_DIR}/${ASSET}"
curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${TMP_DIR}/SHA256SUMS"

EXPECTED="$(awk -v f="${ASSET}" '$2 == f { print $1; exit }' "${TMP_DIR}/SHA256SUMS")"
if [ -z "${EXPECTED}" ]; then
  echo "ERROR: ${ASSET} not found in SHA256SUMS" >&2
  exit 1
fi

ACTUAL="$(shasum -a 256 "${TMP_DIR}/${ASSET}" | awk '{ print $1 }')"
if [ "${ACTUAL}" != "${EXPECTED}" ]; then
  echo "ERROR: SHA-256 mismatch for ${ASSET} (expected ${EXPECTED}, got ${ACTUAL})" >&2
  exit 1
fi

mkdir -p "$(dirname "${DEST}")"
mv "${TMP_DIR}/${ASSET}" "${DEST}"
chmod +x "${DEST}"
echo "Installed ${DEST} (v${VERSION}, ${ARCH}, sha256 verified)."
