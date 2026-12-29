#!/usr/bin/env bash
# Puts the same heavy load on the "busy" Deployment for a minute, with and without its liveness probe.
# Prints requests answered and failed, and container restarts.   Usage: bash overload-test.sh NAMESPACE [CLIENTS] [SECONDS]
set -euo pipefail
cd "$(dirname "$0")"
ns=${1:?usage: overload-test.sh NAMESPACE [CLIENTS] [SECONDS]}
clients=${2:-200}
duration=${3:-60}
k() { kubectl --namespace "$ns" "$@"; }

k apply -f manifests/client.yaml >/dev/null
k wait --for=condition=Ready pod/client --timeout=60s >/dev/null

for liveness in with without; do
  k delete deployment busy --ignore-not-found --wait >/dev/null
  k apply -f manifests/busy.yaml >/dev/null
  if [[ $liveness == without ]]; then
    k patch deployment busy --type json -p '[{"op":"remove","path":"/spec/template/spec/containers/0/livenessProbe"}]' >/dev/null
  fi
  k rollout status deployment/busy --timeout=120s >/dev/null
  echo "$liveness a liveness probe:"
  k exec client -- sh -c '
    end=$(($(date +%s) + '"$duration"')); mkdir -p /results; rm -f /results/*
    for i in $(seq 1 '"$clients"'); do
      ( while [ "$(date +%s)" -lt "$end" ]; do
          if wget -qO /dev/null -T 10 "http://busy/work?ms=500" 2>/dev/null; then echo ok; else echo failed; sleep 0.2; fi
        done > /results/$i ) &
    done
    wait; cat /results/* | sort | uniq -c'
  k get pods -l app=busy -o custom-columns='POD:.metadata.name,RESTARTS:.status.containerStatuses[0].restartCount,READY:.status.containerStatuses[0].ready'
done
