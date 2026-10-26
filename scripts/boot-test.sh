#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-${REPO_DIR}/build}"
TEST_DIR="${BUILD_DIR}/boot-test"
BOOT_TEST_TIMEOUT="${BOOT_TEST_TIMEOUT:-50m}"
BOOT_TEST_CPUS="${BOOT_TEST_CPUS:-2}"

IMAGE_FILE="$(sed -n 's/^IMAGE_FILE=//p' "${BUILD_DIR}/image.env")"
: "${IMAGE_FILE:?missing from ${BUILD_DIR}/image.env}"

mkdir -p "${TEST_DIR}"
cd "${TEST_DIR}"
rm -f disk.qcow2 seed.iso serial.log results.log

qemu-img create -q -f qcow2 -F qcow2 -b "../${IMAGE_FILE}" disk.qcow2 10G

cat > meta-data <<EOF
instance-id: boot-test-$(date +%s)
local-hostname: boot-test
EOF

cat > user-data <<EOF
#cloud-config
write_files:
  - path: /usr/local/sbin/boot-test
    permissions: "0755"
    encoding: b64
    content: $(base64 -w 0 "${REPO_DIR}/guest/boot-test.sh")
runcmd:
  - [systemd-run, --no-block, --unit=boot-test, /usr/local/sbin/boot-test]
EOF

cloud-localds seed.iso user-data meta-data

if [ -w /dev/kvm ]; then
  accel=kvm
  cpu=host
else
  accel=tcg,thread=multi
  cpu=max
fi
echo "Booting ${IMAGE_FILE} with ${accel}, ${BOOT_TEST_CPUS} vCPUs, timeout ${BOOT_TEST_TIMEOUT}"

start="$(date +%s)"
status=0
timeout "${BOOT_TEST_TIMEOUT}" qemu-system-x86_64 \
  -machine q35 -accel "${accel}" -cpu "${cpu}" -smp "${BOOT_TEST_CPUS}" -m 2048 \
  -drive file=disk.qcow2,if=virtio,format=qcow2 \
  -drive file=seed.iso,if=virtio,format=raw,readonly=on \
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
  -display none -monitor none -serial file:serial.log -serial file:results.log \
  -no-reboot || status=$?
echo "The guest ran for $(( $(date +%s) - start ))s (qemu exit status ${status})"

touch results.log
grep -a 'BOOT-TEST' results.log || true
if [ "${status}" -ne 0 ] || ! grep -aq 'BOOT-TEST RESULT PASS' results.log; then
  echo "Boot test failed. Last lines of the serial console:" >&2
  tail -n 60 serial.log >&2
  exit 1
fi
echo "Boot test passed"
