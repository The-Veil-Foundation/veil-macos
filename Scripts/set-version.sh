#!/usr/bin/env bash
# Sets the app version everywhere it is baked in.
#
# The VERSION file at the repository root is the single source of truth: this
# script writes it and updates Config/Version.xcconfig, so the Xcode project
# and the release tag always agree.
#
# Usage: Scripts/set-version.sh 1.3.0
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

VERSION="${1:-}"
if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "usage: Scripts/set-version.sh <major.minor.patch>   (got: '${VERSION}')" >&2
  exit 1
fi

echo "${VERSION}" > VERSION
cat > Config/Version.xcconfig <<EOF
// Single source of truth for the app version (synced with VERSION by Scripts/set-version.sh).
MARKETING_VERSION = ${VERSION}
CURRENT_PROJECT_VERSION = ${VERSION}
EOF

echo "Version set to ${VERSION}: VERSION, Config/Version.xcconfig"
echo
echo "Next: commit, then tag v${VERSION} to publish the release."
