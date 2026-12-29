#!/usr/bin/env bash
# Deletes the course cluster. Built images stay, so the next up.sh is quick.
set -euo pipefail
cd "$(dirname "$0")"
source versions.env
kind delete cluster --name "$CLUSTER_NAME"
