#!/usr/bin/env bash
# Installs python3 (for the repository check) and kind, verified against its published checksum.
set -euo pipefail
cd "$(dirname "$0")"
source versions.env

if ! command -v python3 >/dev/null; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq --no-install-recommends python3 >/dev/null
fi

if command -v kind >/dev/null && [[ "$(kind version)" == *"$KIND_VERSION "* ]]; then
  echo "kind $KIND_VERSION is already installed."
  exit 0
fi

arch=$(dpkg --print-architecture)
url="https://github.com/kubernetes-sigs/kind/releases/download/$KIND_VERSION/kind-linux-$arch"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/kind" "$url"
expected=$(curl -fsSL --retry 3 "$url.sha256sum" | awk '{print $1}')
echo "$expected  $work/kind" | sha256sum --check --quiet
sudo install -m 0755 "$work/kind" /usr/local/bin/kind
kind version
