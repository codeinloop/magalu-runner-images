#!/usr/bin/env bash
set -euo pipefail

: "${CI_COMMIT_TAG:?must run in a tag pipeline}"
: "${CI_API_V4_URL:?}" "${CI_PROJECT_ID:?}" "${CI_JOB_TOKEN:?}" "${COSIGN_VERSION:?}" "${PACKAGE_NAME:?}"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${REPO_DIR}/build}"
IMAGE_FILE="$(sed -n 's/^IMAGE_FILE=//p' "${BUILD_DIR}/image.env")"
: "${IMAGE_FILE:?missing from ${BUILD_DIR}/image.env}"
PACKAGE_URL="${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/packages/generic/${PACKAGE_NAME}/${CI_COMMIT_TAG}"

PATH="$(go env GOPATH)/bin:${PATH}"
export PATH
go install "github.com/sigstore/cosign/v2/cmd/cosign@${COSIGN_VERSION}"

cd "${BUILD_DIR}"
sha256sum "${IMAGE_FILE}" > SHA256SUMS
cat SHA256SUMS
cosign sign-blob --bundle SHA256SUMS.bundle SHA256SUMS

for file in "${IMAGE_FILE}" SHA256SUMS SHA256SUMS.bundle; do
  echo "Uploading ${file}"
  curl --fail --silent --show-error \
    --header "JOB-TOKEN: ${CI_JOB_TOKEN}" \
    --upload-file "${file}" \
    "${PACKAGE_URL}/${file}" >/dev/null
done

for file in SHA256SUMS SHA256SUMS.bundle "${IMAGE_FILE}"; do
  curl --fail --silent --show-error --location --range 0-1023 --output "anonymous-${file}" "${PACKAGE_URL}/${file}"
  echo "Anonymous download works: ${PACKAGE_URL}/${file}"
done
cmp SHA256SUMS anonymous-SHA256SUMS
cmp --bytes=1024 "${IMAGE_FILE}" "anonymous-${IMAGE_FILE}"
rm -f anonymous-*
