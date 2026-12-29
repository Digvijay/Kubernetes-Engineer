#!/usr/bin/env bash
# Starts two training runs of four workers at the same moment on a node with six (pretend) devices,
# several times, and reports whether both finish.
# Usage: bash gang-trials.sh training.yaml|training-gang.yaml [TRIALS]
set -euo pipefail
cd "$(dirname "$0")/manifests"
file=${1:?usage: gang-trials.sh FILE [TRIALS]}
trials=${2:-10}
finished=0
workers() {
  kubectl --namespace "$1" get pods --selector="batch.kubernetes.io/job-name=$2" \
    --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l
}
for trial in $(seq "$trials"); do
  ns=trial-$trial
  kubectl create namespace "$ns" >/dev/null
  for run in run-a run-b; do
    sed "s/forecast/$run/g" "$file" | kubectl --namespace "$ns" apply --filename=- >/dev/null &
  done
  wait
  sleep 4
  line="trial $trial: workers after 4 s: a=$(workers "$ns" run-a) b=$(workers "$ns" run-b)"
  if kubectl --namespace "$ns" wait --for=condition=Complete job --all --timeout=75s >/dev/null 2>&1; then
    finished=$((finished + 1)); line+=", both runs finished"
  else
    line+=", NOT finished after 75 s: a=$(workers "$ns" run-a) b=$(workers "$ns" run-b) still hold devices"
  fi
  echo "$line"
  kubectl delete namespace "$ns" --wait >/dev/null
done
echo "$file: $finished of $trials trials finished"
