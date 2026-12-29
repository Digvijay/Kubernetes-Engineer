#!/usr/bin/env bash
# Eight clients ask the "capped" and the "free" Pod for 100 ms of work, again and again, for ten seconds.
# Prints how many requests were answered and how long they took.   Usage: bash work-test.sh NAMESPACE
set -euo pipefail
ns=${1:?usage: work-test.sh NAMESPACE}
k() { kubectl --namespace "$ns" "$@"; }

k delete pod timer --ignore-not-found --wait >/dev/null
k run timer --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --restart=Never --grace-period=0 -- sleep 600 >/dev/null
k wait --for=condition=Ready pod/timer --timeout=60s >/dev/null

for pod in capped free; do
  ip=$(k get pod "$pod" -o jsonpath='{.status.podIP}')
  k exec timer -- sh -c '
    end=$(($(date +%s) + 10))
    for i in 1 2 3 4 5 6 7 8; do
      ( while [ "$(date +%s)" -lt "$end" ]; do
          ( time wget -qO /dev/null "http://'"$ip"':8080/work?ms=100" ) 2>&1 | grep real
        done ) &
    done
    wait' |
    awk '{ sub("m", "", $2); sub("s", "", $3); print ($2 * 60 + $3) * 1000 }' | sort -n |
    awk -v pod="$pod" '{ ms[NR] = $1 }
      END { printf "%-7s %4d answered   median %4d ms   slowest %4d ms\n", pod, NR, ms[int((NR + 1) / 2)], ms[NR] }'
done
k delete pod timer --wait=false >/dev/null
