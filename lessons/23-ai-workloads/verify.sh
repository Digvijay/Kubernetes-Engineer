#!/usr/bin/env bash
# Runs the whole lesson and checks the claims the chapter makes. No GPU is needed: the devices are pretend.
# It installs the DRA example driver, and creates and deletes a second cluster for gang scheduling.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
source ../../cluster/versions.env

DRIVER=oci://registry.k8s.io/dra-example-driver/charts/dra-example-driver
gang_cluster=$CLUSTER_NAME-gang
main_config=${KUBECONFIG:-$HOME/.kube/config}
gang_config=$main_config-gang
g() { kubectl --kubeconfig "$gang_config" "$@"; }

clean() {
  wait
  kubectl delete namespace verify-23 --ignore-not-found --wait
  helm uninstall dra-example-driver --namespace dra-example-driver --ignore-not-found --wait
  kubectl delete namespace dra-example-driver --ignore-not-found --wait=false
  kind delete cluster --name "$gang_cluster" --kubeconfig "$gang_config"
  rm -f "$gang_config"
}
clean >/dev/null 2>&1
begin verify-23
trap 'clean >/dev/null 2>&1' EXIT

# The second cluster takes a minute, so it starts in the background.
node_image=$(docker inspect "$CLUSTER_NAME-control-plane" --format '{{.Config.Image}}')
kind create cluster --name "$gang_cluster" --kubeconfig "$gang_config" --image "$node_image" \
  --config gang-cluster.yaml --wait 180s >/dev/null 2>&1 &

driver() {
  helm upgrade --install dra-example-driver "$DRIVER" --version 0.5.0 --namespace dra-example-driver \
    --create-namespace --reset-values "$@" --wait --timeout 180s >/dev/null 2>&1
}
within() {
  local end=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [[ $SECONDS -lt $end ]] || { "$@"; return 1; }
    sleep 1
  done
}
# pods LABEL: "RUNNING running, PENDING pending"
pods() {
  k get pods --selector="$1" -o json | jq -r '[.items[] | select(.metadata.deletionTimestamp | not) | .status.phase]
    | "\(map(select(. == "Running")) | length) running, \(map(select(. == "Pending")) | length) pending"'
}

# Whole devices
check "the example driver installs" driver --set kubeletPlugin.numDevices=2
check "it advertises two pretend devices on each worker" bash wait-for-devices.sh 4
k apply -f manifests/one-gpu-each.yaml >/dev/null
check "two Pods get a device each" k rollout status deployment/model --timeout=120s
check "every Pod has its own claim" equals 2 sh -c "kubectl -n $NS get resourceclaims -o name | wc -l"
k scale deployment model --replicas=5 >/dev/null
check "four devices serve four Pods, the fifth waits" within 60 equals "4 running, 1 pending" pods app=model
k delete -f manifests/one-gpu-each.yaml --wait >/dev/null
k wait --for=delete pod --all --timeout=60s >/dev/null 2>&1

# Partitions
driver --set kubeletPlugin.numDevices=1 --set kubeletPlugin.gpuPartitions=4
check "it lists four quarters and the whole of each device" bash wait-for-devices.sh 10
k apply -f manifests/quarter-gpu.yaml >/dev/null
check "two small models get a quarter each" k rollout status deployment/small --timeout=60s
check "on two different devices" equals 2 sh -c "kubectl -n $NS get pods -l app=small -o jsonpath='{range .items[*]}{.spec.nodeName}{\"\n\"}{end}' | sort -u | wc -l"
k apply -f manifests/whole-gpu.yaml >/dev/null
sleep 5
check "so no whole device is left for the large model" equals Pending k get pod large -o jsonpath='{.status.phase}'
k scale deployment small --replicas=1 >/dev/null
check "one small model less frees a whole device" k wait --for=condition=Ready pod/large --timeout=60s
k delete -f manifests/quarter-gpu.yaml -f manifests/whole-gpu.yaml --wait >/dev/null
k wait --for=delete pod --all --timeout=60s >/dev/null 2>&1

# Consumable capacity
driver --set kubeletPlugin.numDevices=1 --set gpuAllowMultipleAllocations=true
check "it lists one shareable device on each worker" bash wait-for-devices.sh 2
k apply -f manifests/broken.yaml >/dev/null
sleep 5
check "the exercise is broken as intended" within 30 equals "2 running, 2 pending" pods app=shared
k delete -f manifests/broken.yaml --wait >/dev/null
k apply -f manifests/shared-gpu.yaml >/dev/null
check "and its solution fits four models on two devices" within 60 equals "4 running, 0 pending" pods app=shared
k delete -f manifests/shared-gpu.yaml --wait >/dev/null

# An update of a model server when every device is in use
k apply -f manifests/one-gpu-each.yaml >/dev/null
k rollout status deployment/model --timeout=60s >/dev/null
k rollout restart deployment/model >/dev/null
stuck() { ! k rollout status deployment/model --timeout=12s; }
check "a default update waits for a device that is not there" stuck
k patch deployment model -p '{"spec": {"strategy": {"rollingUpdate": {"maxSurge": 0, "maxUnavailable": 1}}}}' >/dev/null
check "with maxSurge 0 it finishes" k rollout status deployment/model --timeout=60s
k delete -f manifests/one-gpu-each.yaml --wait=false >/dev/null

# Without the feature gates the field is lost, without an error
k apply -f manifests/training-gang.yaml >/dev/null
check "a default cluster drops spec.scheduling silently" equals "" k get job forecast -o jsonpath='{.spec.scheduling}'
k delete -f manifests/training-gang.yaml --wait=false >/dev/null

# Gang scheduling
wait
check "the second cluster is ready" g wait --for=condition=Ready nodes --all --timeout=120s
export KUBECONFIG=$gang_config
kubectl create namespace "$NS" >/dev/null
gpus() {
  kubectl patch node "$gang_cluster-worker" --subresource=status --type=merge \
    -p "{\"status\": {\"capacity\": {\"example.com/gpu\": \"$1\"}}}" >/dev/null
  within 40 equals "$1" kubectl get node "$gang_cluster-worker" -o jsonpath='{.status.allocatable.example\.com/gpu}'
}
gpus 3
k apply -f manifests/training.yaml >/dev/null
check "one by one: three of four workers start and hold every device" within 90 equals "3 running, 1 pending" pods app=forecast
k apply -f manifests/report.yaml >/dev/null
sleep 5
check "so a small job cannot run either" equals "0 running, 1 pending" pods batch.kubernetes.io/job-name=report
k delete -f manifests/training.yaml -f manifests/report.yaml --wait >/dev/null

k apply -f manifests/training-gang.yaml >/dev/null
sleep 5
check "as a gang: no worker starts" equals "0 running, 4 pending" pods app=forecast
check "the PodGroup says why" equals Unschedulable \
  k get podgroups -o jsonpath='{.items[0].status.conditions[?(@.type=="PodGroupInitiallyScheduled")].reason}'
k apply -f manifests/report.yaml >/dev/null
check "and the small job runs" k wait --for=condition=Complete job/report --timeout=60s
gpus 4
check "with a fourth device the whole gang runs" k wait --for=condition=Complete job/forecast --timeout=120s
export KUBECONFIG=$main_config

finish
