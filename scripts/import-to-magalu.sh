#!/usr/bin/env bash
set -euo pipefail

PROJECT_PATH="codeinloop/magalu-runner-images"
PROJECT_ID="88115186"
PACKAGE_NAME="ubuntu-noble-docker"
MGC_MIN_VERSION="0.44.0"
MGC_CALL_TIMEOUT="2m"
STATUS_READ_ATTEMPTS=4

usage() {
  cat <<EOF
Usage: $(basename "$0") --version <tag> --bucket <bucket> [options]

Imports a published image into Magalu Cloud as a custom image. Magalu only
imports from an Object Storage presigned URL, so the image is downloaded from
the GitLab package registry, verified, uploaded to the bucket, imported, and
the uploaded object is deleted afterwards.

Required:
  --version <tag>          Release tag, for example v1.0.0
  --bucket <bucket>        Existing private bucket used for the upload

Options:
  --name <name>            Custom image name (default: derived from the image file)
  --region <region>        Magalu region (default: the mgc CLI default)
  --disk <GB>              Minimum disk requirement (default: 10)
  --ram <GB>               Minimum RAM requirement (default: 1)
  --vcpu <count>           Minimum vCPU requirement (default: 1)
  --url-expiry <hours>     Presigned URL lifetime, 1 to 24 (default: 12)
  --wait <minutes>         Maximum time to wait for the image to be active (default: 60)
  --upload-timeout <min>   Maximum time for the upload to the bucket (default: 60)
  --keep-object            Keep the uploaded object in the bucket
  --package-url <url>      Base URL of the release files (default: this project's
                           GitLab package registry for the tag)
  -h, --help               Show this help

Requires mgc ${MGC_MIN_VERSION} or newer, logged in to the target tenant, plus curl,
jq and sha256sum. The signature is checked when cosign is installed.
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

version=""
bucket=""
name=""
region=""
disk=10
ram=1
vcpu=1
url_expiry=12
wait_minutes=60
upload_minutes=60
keep_object=false
package_url=""

while [ $# -gt 0 ]; do
  case "$1" in
    --version) version="${2:?}"; shift 2 ;;
    --bucket) bucket="${2:?}"; shift 2 ;;
    --name) name="${2:?}"; shift 2 ;;
    --region) region="${2:?}"; shift 2 ;;
    --disk) disk="${2:?}"; shift 2 ;;
    --ram) ram="${2:?}"; shift 2 ;;
    --vcpu) vcpu="${2:?}"; shift 2 ;;
    --url-expiry) url_expiry="${2:?}"; shift 2 ;;
    --wait) wait_minutes="${2:?}"; shift 2 ;;
    --upload-timeout) upload_minutes="${2:?}"; shift 2 ;;
    --keep-object) keep_object=true; shift ;;
    --package-url) package_url="${2:?}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done

[ -n "${version}" ] || { usage >&2; die "--version is required"; }
[ -n "${bucket}" ] || { usage >&2; die "--bucket is required"; }
[[ "${version}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--version must look like v1.2.3"
if ! [[ "${url_expiry}" =~ ^[1-9][0-9]*$ ]] || [ "${url_expiry}" -gt 24 ]; then
  die "--url-expiry must be 1 to 24 hours"
fi
for number in "${disk}" "${ram}" "${vcpu}" "${wait_minutes}" "${upload_minutes}"; do
  [[ "${number}" =~ ^[1-9][0-9]*$ ]] || die "--disk, --ram, --vcpu, --wait and --upload-timeout must be positive integers"
done

for tool in mgc curl jq sha256sum; do
  command -v "${tool}" >/dev/null || die "${tool} is not installed"
done

mgc_version="$(mgc --version 2>/dev/null | tr -d '\r' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)"
[ -n "${mgc_version}" ] || die "could not read the mgc version"
if [ "$(printf '%s\n%s\n' "${MGC_MIN_VERSION}" "${mgc_version}" | sort -V | head -n 1)" != "${MGC_MIN_VERSION}" ]; then
  die "mgc ${mgc_version} is too old, ${MGC_MIN_VERSION} or newer is required"
fi

mgc_args=(--no-confirm)
if [ -n "${region}" ]; then
  mgc_args+=(--region "${region}")
fi

redact() {
  sed -E 's#https?://[^[:space:]"]*[?&]X-Amz-[^[:space:]"]*#[presigned URL]#g'
}

json() {
  jq -r "$@" | tr -d '\r'
}

run_mgc_timeout() {
  local timeout="$1" output errors status=0
  shift
  errors="$(mktemp)"
  output="$(mgc "$@" "${mgc_args[@]}" --cli.timeout "${timeout}" -o json 2>"${errors}")" || status=$?
  if [ "${status}" -ne 0 ]; then
    { printf '%s\n' "${output}"; cat "${errors}"; } | tr -d '\r' | redact >&2
    rm -f "${errors}"
    return "${status}"
  fi
  rm -f "${errors}"
  printf '%s\n' "${output}" | tr -d '\r' | sed -n '/^[[:space:]]*[[{]/,$p'
}

run_mgc() {
  run_mgc_timeout "${MGC_CALL_TIMEOUT}" "$@"
}

workdir="$(mktemp -d)"
object=""
uploaded=false
import_state=none
cleanup() {
  if [ "${uploaded}" = true ]; then
    if [ "${keep_object}" = true ]; then
      echo "The object ${object} was kept"
    elif [ "${import_state}" = running ]; then
      echo "The import may still be running, so the object ${object} was kept; delete it once the image is active or has failed" >&2
    else
      echo "Deleting ${object}"
      run_mgc object-storage objects delete --dst "${object}" >/dev/null || echo "warning: could not delete ${object}, delete it by hand" >&2
    fi
  fi
  rm -rf "${workdir}"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

package_url="${package_url:-https://gitlab.com/api/v4/projects/${PROJECT_ID}/packages/generic/${PACKAGE_NAME}/${version}}"
cd "${workdir}"

echo "Downloading the checksums of ${version}"
curl --fail --silent --show-error --location --remote-name "${package_url}/SHA256SUMS"
curl --fail --silent --show-error --location --remote-name "${package_url}/SHA256SUMS.bundle"

if command -v cosign >/dev/null; then
  cosign verify-blob --bundle SHA256SUMS.bundle \
    --certificate-identity "https://gitlab.com/${PROJECT_PATH}//.gitlab-ci.yml@refs/tags/${version}" \
    --certificate-oidc-issuer https://gitlab.com \
    SHA256SUMS
else
  echo "warning: cosign is not installed, the SHA256SUMS signature is not checked" >&2
fi

[ "$(wc -l < SHA256SUMS)" -eq 1 ] || die "SHA256SUMS must list exactly one file"
image_file="$(awk '{sub(/^\*/, "", $2); print $2}' SHA256SUMS)"
[[ "${image_file}" =~ ^[A-Za-z0-9._-]+\.qcow2$ ]] || die "unexpected file name in SHA256SUMS: ${image_file}"

if [ -z "${name}" ]; then
  name="$(basename "${image_file}" .qcow2 | tr '.' '-')"
fi
[[ "${name}" =~ ^[A-Za-z0-9_-]+$ ]] || die "the image name may only contain letters, digits, dashes and underscores: ${name}"

echo "Checking that no custom image is named ${name}"
existing="$(run_mgc virtual-machine images custom list --name "${name}" | jq --arg name "${name}" '[.images[]? | select(.name == $name)]')"
if [ "$(json 'length' <<<"${existing}")" -gt 0 ]; then
  die "a custom image named ${name} already exists ($(json '.[0] | "id \(.id), status \(.status)"' <<<"${existing}")); choose another --name"
fi

echo "Checking the bucket ${bucket}"
run_mgc object-storage buckets get --bucket "${bucket}" >/dev/null || die "the bucket ${bucket} is not accessible"

echo "Downloading ${image_file}"
curl --fail --silent --show-error --location --remote-name "${package_url}/${image_file}"
sha256sum --check --strict SHA256SUMS

object="${bucket}/${PACKAGE_NAME}/${version}/${image_file}"
echo "Uploading to ${object}"
uploaded=true
run_mgc_timeout "${upload_minutes}m" object-storage objects upload --src "${image_file}" --dst "${object}" >/dev/null

url_file="presigned-url"
(
  umask 077
  run_mgc object-storage objects presign --dst "${object}" --method GET --expires-in "${url_expiry}h" | json '.url' | tr -d '\n' > "${url_file}"
)
grep -q '^https://' "${url_file}" || die "mgc did not return a presigned URL"

echo "Creating the custom image ${name}"
created="$(run_mgc virtual-machine images custom create \
  --name "${name}" \
  --url "%${url_file}" \
  --platform linux \
  --architecture x86/64 \
  --license unlicensed \
  --version "${version}" \
  --description "Ubuntu 24.04 with Docker, ${image_file}, from ${PROJECT_PATH} ${version}" \
  --requirements.disk "${disk}" \
  --requirements.ram "${ram}" \
  --requirements.vcpu "${vcpu}")" || die "the import request failed"
rm -f "${url_file}"
image_id="$(json '.id' <<<"${created}")"
if [ -z "${image_id}" ] || [ "${image_id}" = null ]; then
  die "the import response has no image id"
fi
import_state=running
echo "Import started, image id ${image_id}"

deadline=$(( $(date +%s) + wait_minutes * 60 ))
read_failures=0
while :; do
  if image="$(run_mgc virtual-machine images custom get --id "${image_id}")"; then
    read_failures=0
    status="$(json '.status' <<<"${image}")"
    case "${status}" in
      pending|creating|importing)
        ;;
      active)
        import_state=active
        echo "The image ${name} (${image_id}) is active"
        break
        ;;
      *)
        import_state=failed
        die "the import ended with status ${status}"
        ;;
    esac
  else
    read_failures=$((read_failures + 1))
    if [ "${read_failures}" -ge "${STATUS_READ_ATTEMPTS}" ]; then
      die "could not read the image status ${read_failures} times in a row"
    fi
    status="unknown, read failed ${read_failures} time(s)"
  fi
  if [ "$(date +%s)" -ge "${deadline}" ]; then
    die "the image is still ${status} after ${wait_minutes} minute(s)"
  fi
  if [ "${read_failures}" -gt 0 ]; then
    echo "Could not read the status, retrying"
    sleep $((read_failures * 10))
  else
    echo "Status ${status}, waiting"
    sleep 30
  fi
done
