#!/usr/bin/env bash
set -euo pipefail

: "${APT_SNAPSHOT:?}"

CA_BOOTSTRAP_VERSION="20240203"

export DEBIAN_FRONTEND=noninteractive

apt_options=()
if [ -n "${APT_CACHE_DIR:-}" ]; then
  mkdir -p "${APT_CACHE_DIR}/partial"
  apt_options=(-o "Dir::Cache::Archives=${APT_CACHE_DIR}")
fi

if ! dpkg-query -W -f '${Status}' ca-certificates 2>/dev/null | grep -q 'install ok installed'; then
  apt-get update -qq
  apt-get "${apt_options[@]}" install -qq -y --no-install-recommends "ca-certificates=${CA_BOOTSTRAP_VERSION}" >/dev/null
fi

sed -i -E "s#^URIs: .*#URIs: https://snapshot.ubuntu.com/ubuntu/${APT_SNAPSHOT}/#" /etc/apt/sources.list.d/ubuntu.sources
apt-get update -qq
apt-get "${apt_options[@]}" install -qq -y --no-install-recommends ca-certificates "$@" >/dev/null

echo "Installed from the Ubuntu archive snapshot ${APT_SNAPSHOT}:"
dpkg-query -W -f '  ${Package} ${Version}\n' ca-certificates "$@"
