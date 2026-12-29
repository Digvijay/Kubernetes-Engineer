#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
# Installs metrics-server when it is missing, and removes it again afterwards.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-13

metrics_server=https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.2/components.yaml
installed=false
cleanup() {
  kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null
  if $installed; then kubectl delete -f "$metrics_server" --ignore-not-found --wait=false >/dev/null; fi
}
trap cleanup EXIT

fails() { ! "$@"; }
within() { # within SECONDS command...: repeat until the command succeeds
  local end=$((SECONDS + $1)); shift
  until "$@" >/dev/null 2>&1; do ((SECONDS < end)) || { "$@"; return 1; }; sleep 2; done
}
ready() { k rollout status "deployment/$1" --timeout=120s; }
desired() { k get hpa booking -o jsonpath='{.status.desiredReplicas}'; }
measured() { [[ "$(k get hpa "${1:-booking}" -o jsonpath='{.status.currentMetrics[0]}')" == *averageUtilization* ]]; }
more_than_two() { [[ "$(desired)" -gt 2 ]]; }
two_ready() { [[ "$(k get deployment booking -o jsonpath='{.spec.replicas} {.status.readyReplicas}')" == "2 2" ]]; }

if ! kubectl get apiservice v1beta1.metrics.k8s.io >/dev/null 2>&1; then
  installed=true
  kubectl apply -f "$metrics_server" >/dev/null
  kubectl -n kube-system patch deployment metrics-server --type=json \
    -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null
fi
check "metrics-server measures the nodes" within 180 kubectl top nodes

k apply -f manifests/booking.yaml -f manifests/hpa.yaml >/dev/null
check "the autoscaler raises one Pod to the minimum of two" within 60 two_ready
check "it can read the CPU use" within 120 measured
check "scaling to zero on CPU is refused" says "to support scaling to zero replicas" \
  k patch hpa booking -p '{"spec":{"minReplicas":0}}'

# Up
k apply -f manifests/load.yaml >/dev/null
start=$SECONDS
check "load adds Pods" within 180 more_than_two
echo "      after $((SECONDS - start)) seconds: $(desired) Pods wanted"
reset() { sed 's/^  # No .*/  replicas: 2/' manifests/booking.yaml | k apply -f - -o json | jq -r '.items[]?.spec.replicas // empty'; }
check "a file with a replica count overrules the autoscaler" equals 2 reset

# Down
k patch hpa booking -p '{"spec":{"behavior":{"scaleDown":{"stabilizationWindowSeconds":15}}}}' >/dev/null
k delete deployment load --wait=false >/dev/null
start=$SECONDS
check "without load it returns to two" within 180 two_ready
echo "      after $((SECONDS - start)) seconds, with a window of 15 seconds instead of 300"

# Resize without a restart
pod=$(k get pod -l app=booking -o json | jq -r '[.items[] | select(.metadata.deletionTimestamp == null)][0].metadata.name')
status() { k get pod "$pod" -o jsonpath="{.status.containerStatuses[0].$1}"; }
k patch pod "$pod" --subresource resize \
  -p '{"spec":{"containers":[{"name":"booking","resources":{"requests":{"cpu":"100m"},"limits":{"cpu":"100m"}}}]}}' >/dev/null
check "a running Pod gets a new CPU limit" within 30 equals 100m status resources.limits.cpu
check "without a restart" equals 0 status restartCount
check "the Deployment does not know about it" equals 200m \
  k get deployment booking -o jsonpath='{.spec.template.spec.containers[0].resources.requests.cpu}'

# Exercise
k apply -f manifests/broken.yaml >/dev/null
ready tickets >/dev/null
check "the exercise is broken as intended" within 90 says "missing request for cpu in container log-shipper" k describe hpa tickets
k patch hpa tickets --type=json -p '[{"op":"replace","path":"/spec/metrics","value":[{"type":"ContainerResource",
  "containerResource":{"name":"cpu","container":"tickets","target":{"type":"Utilization","averageUtilization":70}}}]}]' >/dev/null
container_measured() { says averageUtilization k get hpa tickets -o jsonpath='{.status.currentMetrics[0].containerResource.current}'; }
check "measuring only the main container works" within 90 container_measured

finish
