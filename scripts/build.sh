#!/usr/bin/env bash
set -euo pipefail

: "${APT_SNAPSHOT:?}"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${REPO_DIR}/build}"
BASE="${BUILD_DIR}/base/ubuntu-24.04-server-cloudimg-amd64.img"
WORK="${BUILD_DIR}/work.qcow2"
GROUPS_CFG="${BUILD_DIR}/90-docker-group.cfg"
SNAPSHOT_URI="https://snapshot.ubuntu.com/ubuntu/${APT_SNAPSHOT}/"

export LIBGUESTFS_BACKEND="${LIBGUESTFS_BACKEND:-direct}"

step() {
  echo "== $1 ($(date -u +%H:%M:%S))"
}

serial="$(cat "${BUILD_DIR}/base/serial")"
cp "${BASE}" "${WORK}"

step "reading the default user groups of the base image"
groups="$(virt-cat -a "${WORK}" /etc/cloud/cloud.cfg | python3 -c '
import sys, yaml
groups = yaml.safe_load(sys.stdin)["system_info"]["default_user"]["groups"]
if isinstance(groups, str):
    groups = [g.strip() for g in groups.split(",")]
if "docker" in groups:
    sys.exit("docker is already a default group")
print(", ".join(groups + ["docker"]))
')"
printf 'system_info:\n  default_user:\n    groups: [%s]\n' "${groups}" > "${GROUPS_CFG}"
cat "${GROUPS_CFG}"

step "installing Docker from the Ubuntu archive snapshot ${APT_SNAPSHOT}"
virt-customize --format qcow2 -a "${WORK}" --network \
  --run-command "cp -a /etc/apt/sources.list.d/ubuntu.sources /var/tmp/ubuntu.sources.orig" \
  --run-command "cp -a /var/lib/apt/lists /var/tmp/apt-lists.orig" \
  --run-command "sed -i -E 's#^URIs: .*#URIs: ${SNAPSHOT_URI}#' /etc/apt/sources.list.d/ubuntu.sources" \
  --run-command "apt-get update -q --error-on=any" \
  --run-command "DEBIAN_FRONTEND=noninteractive apt-get install -q -y --no-install-recommends docker.io pigz" \
  --run-command "mv /var/tmp/ubuntu.sources.orig /etc/apt/sources.list.d/ubuntu.sources" \
  --run-command "rm -rf /var/lib/apt/lists && mv /var/tmp/apt-lists.orig /var/lib/apt/lists" \
  --run-command "apt-get clean" \
  --run-command "systemctl enable docker.service containerd.service" \
  --run-command "getent group docker" \
  --upload "${GROUPS_CFG}:/etc/cloud/cloud.cfg.d/90-docker-group.cfg" \
  --chmod "0644:/etc/cloud/cloud.cfg.d/90-docker-group.cfg" \
  --run-command "cloud-init clean --logs --seed"

docker_package="$(virt-cat -a "${WORK}" /var/lib/dpkg/status | awk '/^Package: docker.io$/ {found = 1; next} found && /^Version:/ {print $2; found = 0}')"
if [ -z "${docker_package}" ]; then
  echo "docker.io is not installed" >&2
  exit 1
fi
docker_version="${docker_package%%-*}"

step "preparing the image as a template"
virt-sysprep --format qcow2 -a "${WORK}" --operations defaults,-customize

step "checking the template"
template="$(guestfish --ro --format=qcow2 -a "${WORK}" -i <<'EOF'
echo ssh-host-keys
glob-expand /etc/ssh/ssh_host_*
echo cloud-init-instances
glob-expand /var/lib/cloud/instance*
echo shell-history
glob-expand /root/.*history
glob-expand /home/*/.*history
echo machine-id-bytes
filesize /etc/machine-id
EOF
)"
expected="$(printf '%s\n' ssh-host-keys cloud-init-instances shell-history machine-id-bytes 0)"
if [ "${template}" != "${expected}" ]; then
  echo "The image is not a clean template:" >&2
  printf '%s\n' "${template}" >&2
  exit 1
fi
echo "no SSH host keys, no cloud-init instance, no shell history, empty /etc/machine-id"

step "zeroing the free space"
virt-sparsify --in-place --format qcow2 "${WORK}"

image_name="noble-${serial}-docker-${docker_version}"
image_file="${image_name}.qcow2"

step "compressing to ${image_file}"
qemu-img convert -c -O qcow2 "${WORK}" "${BUILD_DIR}/${image_file}"
rm -f "${WORK}"
qemu-img check "${BUILD_DIR}/${image_file}"

virtual_bytes="$(qemu-img info --output=json "${BUILD_DIR}/${image_file}" | python3 -c 'import json, sys; print(json.load(sys.stdin)["virtual-size"])')"
file_bytes="$(stat -c %s "${BUILD_DIR}/${image_file}")"
sha256="$(sha256sum "${BUILD_DIR}/${image_file}" | cut -d' ' -f1)"

cat > "${BUILD_DIR}/image.env" <<EOF
IMAGE_NAME=${image_name}
IMAGE_FILE=${image_file}
IMAGE_SHA256=${sha256}
IMAGE_FILE_BYTES=${file_bytes}
IMAGE_VIRTUAL_BYTES=${virtual_bytes}
IMAGE_UBUNTU_SERIAL=${serial}
IMAGE_DOCKER_PACKAGE=${docker_package}
IMAGE_DOCKER_VERSION=${docker_version}
EOF

step "done"
cat "${BUILD_DIR}/image.env"
