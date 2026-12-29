#!/usr/bin/env bash
# Creates the course cluster (one control plane, two workers) and loads the course app images.
# Safe to run again: it only does what is missing. The dev container runs it on every start, because the
# nodes are containers that stop with it.
set -euo pipefail
cd "$(dirname "$0")"
source versions.env

for _ in $(seq 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
docker info >/dev/null || { echo "Docker is not running. Its log is in /tmp/dockerd.log"; exit 1; }

published="kindest/node:$KUBERNETES_VERSION"
node_image="$published"
if ! docker image inspect "$published" >/dev/null 2>&1 && ! docker pull --quiet "$published" >/dev/null 2>&1; then
  # A new Kubernetes release is usually out before kind publishes an image for it.
  node_image="ferry-node:$KUBERNETES_VERSION"
  if ! docker image inspect "$node_image" >/dev/null 2>&1; then
    echo "No published kind image for $KUBERNETES_VERSION yet. Building one from the official release (first time only)..."
    kind build node-image "$KUBERNETES_VERSION" --image "$node_image"
  fi
fi

if ! kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  kind create cluster --name "$CLUSTER_NAME" --image "$node_image" --config kind.yaml --wait 180s
else
  kind get nodes --name "$CLUSTER_NAME" | xargs docker start >/dev/null
  kind export kubeconfig --name "$CLUSTER_NAME" --quiet
fi
for _ in $(seq 60); do kubectl get --raw /readyz >/dev/null 2>&1 && break; sleep 2; done
kubectl wait --for=condition=Ready nodes --all --timeout=180s

# On x64, kind covers two files in each node's /sys. Linux then refuses to mount /sys for Pods that have their
# own user namespace (lesson 15). One untouched copy anywhere in the node is enough to allow it again.
for node in $(kind get nodes --name "$CLUSTER_NAME"); do
  docker exec "$node" sh -c 'mkdir -p /run/plain-sysfs && { mountpoint -q /run/plain-sysfs || mount -t sysfs -o ro,nosuid,nodev,noexec sysfs /run/plain-sysfs; }'
done

for version in v1 v2; do
  docker build --quiet --build-arg "VERSION=$version" --tag "ferry/booking:$version" ../app >/dev/null
done
kind load docker-image --name "$CLUSTER_NAME" ferry/booking:v1 ferry/booking:v2
kubectl get nodes
