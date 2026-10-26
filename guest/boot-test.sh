#!/usr/bin/env bash
set -uo pipefail

exec >/dev/ttyS1 2>&1

failures=0

pass() {
  echo "BOOT-TEST PASS $1"
}

fail() {
  echo "BOOT-TEST FAIL $1"
  failures=$((failures + 1))
}

check() {
  local name="$1"
  shift
  local output
  if output="$("$@" 2>&1)"; then
    pass "${name}"
  else
    fail "${name}"
    printf '%s\n' "${output}" | tail -n 20
  fi
}

has_groups() {
  local user_groups
  user_groups=" $(id -nG ubuntu) "
  for group in "$@"; do
    [[ "${user_groups}" == *" ${group} "* ]] || return 1
  done
}

local_container() {
  local rootfs
  rootfs="$(mktemp -d)"
  cp --parents /usr/bin/true "${rootfs}/"
  ldd /usr/bin/true | grep -o '/[^ ]*' | xargs -I{} cp --parents -L {} "${rootfs}/"
  tar -C "${rootfs}" -c . | runuser -u ubuntu -- docker import - boot-test/true:local >/dev/null
  runuser -u ubuntu -- docker run --rm --network none boot-test/true:local /usr/bin/true
}

cloud-init status --wait >/dev/null
echo "BOOT-TEST INFO cloud-init finished $(cut -d. -f1 /proc/uptime)s after boot"
check cloud-init-done cloud-init status --long
check ubuntu-groups has_groups adm cdrom dip lxd sudo docker
echo "BOOT-TEST INFO ubuntu groups: $(id -nG ubuntu)"
check docker-active systemctl is-active docker.service
check docker-info-as-ubuntu runuser -u ubuntu -- docker info --format '{{.ServerVersion}}'
echo "BOOT-TEST INFO docker server $(runuser -u ubuntu -- docker version --format '{{.Server.Version}}' 2>/dev/null)"
check docker-run-local local_container
if runuser -u ubuntu -- timeout 300 docker run --rm hello-world >/dev/null 2>&1; then
  pass docker-run-hello-world
else
  echo "BOOT-TEST WARN docker-run-hello-world could not pull from Docker Hub"
fi
check ssh-host-keys test -s /etc/ssh/ssh_host_ed25519_key
check machine-id test -s /etc/machine-id
check root-grown test "$(df --output=size -BG / | tail -n 1 | tr -dc 0-9)" -ge 8

if [ "${failures}" -eq 0 ]; then
  echo "BOOT-TEST RESULT PASS"
else
  echo "BOOT-TEST RESULT FAIL ${failures}"
fi
systemctl poweroff
