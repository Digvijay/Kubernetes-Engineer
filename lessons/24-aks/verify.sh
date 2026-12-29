#!/usr/bin/env bash
# Checks that this lesson's manifests behave the same on the course cluster and on v1.37, the newest
# version AKS offers. Needs no Azure account. Creates and deletes a second kind cluster.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
source ../../cluster/versions.env

AKS_VERSION=v1.37.0
older_cluster=$CLUSTER_NAME-137
main_config=${KUBECONFIG:-$HOME/.kube/config}
older_config=$main_config-137

clean() {
  wait
  kind delete cluster --name "$older_cluster" --kubeconfig "$older_config"
  rm -f "$older_config"
  kubectl --kubeconfig "$main_config" delete namespace verify-24 --ignore-not-found --wait="$1"
}
clean true >/dev/null 2>&1
begin verify-24
trap 'clean false >/dev/null 2>&1' EXIT

# The second cluster takes a minute (more when its image must be downloaded), so it starts in the background.
{
  kind create cluster --name "$older_cluster" --kubeconfig "$older_config" \
    --image "kindest/node:$AKS_VERSION" --wait 180s &&
    kind load docker-image --name "$older_cluster" ferry/booking:v1
} >/dev/null 2>&1 &

archive() { kubectl get --raw "/api/v1/namespaces/$NS/pods/archive-0:8080/proxy/bookings"; }
book() { kubectl create --raw "/api/v1/namespaces/$NS/pods/archive-0:8080/proxy/bookings?name=Ana" -f /dev/null; }
aks_overlay() {
  kubectl kustomize manifests/overlays/aks | sed "s/namespace: ferry/namespace: $NS/" |
    k apply --dry-run=server --validate=strict -f -
}
signal() { k get deployment harbour-bell -o jsonpath='{.spec.template.spec.containers[0].lifecycle.stopSignal}'; }
bell_rings() {
  local pod
  k rollout status deployment/harbour-bell --timeout=90s
  pod=$(k get pods --selector=app=harbour-bell --field-selector=status.phase=Running --sort-by=.metadata.creationTimestamp -o name | tail -1)
  { sleep 2; k delete "$pod" >/dev/null; } &
  k logs --follow "$pod" | grep "ringing the bell"
}

suite() {
  local on="on $1:"
  k apply -k manifests/overlays/local >/dev/null
  check "$on three booking Pods become ready" k rollout status deployment/booking --timeout=120s
  check "$on the archive gets a disk from the default storage class" k rollout status statefulset/archive --timeout=120s
  check "$on a booking is stored" book
  k delete pod archive-0 --wait >/dev/null
  k rollout status statefulset/archive --timeout=90s >/dev/null
  check "$on and survives a new Pod" sh -c "$(declare -f archive); NS=$NS; archive | grep -q Ana"
  check "$on one Pod at a time may be evicted" equals 1 k get poddisruptionbudget booking -o jsonpath='{.status.disruptionsAllowed}'
  check "$on the API server accepts the AKS version of the files" aks_overlay
  check "$on the exercise is accepted" k apply -f manifests/broken.yaml
}

check "the course cluster runs $KUBERNETES_VERSION" equals "$KUBERNETES_VERSION" sh -c "kubectl version -o json | jq -r .serverVersion.gitVersion"
suite "$KUBERNETES_VERSION"
check "$KUBERNETES_VERSION keeps the stop signal" equals SIGUSR1 signal
check "and the bell rings" bell_rings

wait
export KUBECONFIG=$older_config
check "the second cluster runs $AKS_VERSION" equals "$AKS_VERSION" sh -c "kubectl version -o json | jq -r .serverVersion.gitVersion"
kubectl create namespace "$NS" >/dev/null
suite "$AKS_VERSION"
check "$AKS_VERSION dropped the stop signal without an error" equals "" signal
sed -e "s/ USR1$/ TERM/" -e '/lifecycle:/d' -e '/stopSignal:/d' manifests/broken.yaml | k apply -f - >/dev/null
check "the portable solution rings on $AKS_VERSION too" bell_rings
export KUBECONFIG=$main_config

finish
