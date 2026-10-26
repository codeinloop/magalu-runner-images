#!/usr/bin/env bash
set -euo pipefail

: "${UBUNTU_SERIAL:?}" "${UBUNTU_KEY_FINGERPRINT:?}"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${REPO_DIR}/build}"
BASE_URL="https://cloud-images.ubuntu.com/releases/noble/release-${UBUNTU_SERIAL}"
BASE_IMAGE="ubuntu-24.04-server-cloudimg-amd64.img"

mkdir -p "${BUILD_DIR}/base"
cd "${BUILD_DIR}/base"

for file in SHA256SUMS SHA256SUMS.gpg "${BASE_IMAGE}"; do
  curl --fail --silent --show-error --location --retry 3 --output "${file}" "${BASE_URL}/${file}"
done

GNUPGHOME="$(mktemp -d)"
export GNUPGHOME
trap 'rm -rf "${GNUPGHOME}"' EXIT
gpg --batch --quiet --import "${REPO_DIR}/keys/ubuntu-cloud-images.asc"
status="$(gpg --batch --status-fd 1 --verify SHA256SUMS.gpg SHA256SUMS 2>/dev/null || true)"
if ! grep -q "^\[GNUPG:\] VALIDSIG ${UBUNTU_KEY_FINGERPRINT} " <<<"${status}"; then
  echo "SHA256SUMS is not signed by ${UBUNTU_KEY_FINGERPRINT}" >&2
  exit 1
fi
echo "SHA256SUMS is signed by ${UBUNTU_KEY_FINGERPRINT}"

awk -v image="${BASE_IMAGE}" '$2 == image || $2 == "*" image' SHA256SUMS > base.sha256
if [ "$(wc -l < base.sha256)" -ne 1 ]; then
  echo "no single SHA256SUMS entry for ${BASE_IMAGE}" >&2
  exit 1
fi
sha256sum --check --strict base.sha256
echo "${UBUNTU_SERIAL}" > serial
