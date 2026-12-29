#!/usr/bin/env bash
# Sends requests to the booking Service without a pause while the Deployment is updated three times.
# Prints how many succeeded and failed.   Usage: bash traffic-test.sh NAMESPACE
set -euo pipefail
ns=${1:?usage: traffic-test.sh NAMESPACE}
k() { kubectl --namespace "$ns" "$@"; }

k delete pod client --ignore-not-found --wait >/dev/null
k run client --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --restart=Never -- sh -c '
  end=$(($(date +%s) + 25)); ok=0; failed=0
  while [ "$(date +%s)" -lt "$end" ]; do
    if wget -qO- -T 2 http://booking/ >/dev/null 2>/tmp/error; then ok=$((ok + 1))
    else failed=$((failed + 1)); cat /tmp/error; fi
  done
  echo "ok=$ok failed=$failed"' >/dev/null
k wait --for=condition=Ready pod/client --timeout=60s >/dev/null

for _ in 1 2 3; do
  version=v2
  [[ "$(k get deployment booking -o jsonpath='{.spec.template.spec.containers[0].image}')" == *:v2 ]] && version=v1
  k set image deployment/booking "booking=ferry/booking:$version" >/dev/null
  k rollout status deployment/booking --timeout=120s >/dev/null
done
k wait --for=jsonpath='{.status.phase}'=Succeeded pod/client --timeout=120s >/dev/null
k logs client | sort | uniq -c | sort -rn
k delete pod client --wait=false >/dev/null
