#!/usr/bin/env bash
# Prints one line each time the autoscaler's view of the booking Deployment changes.
# Usage: bash watch-scaling.sh NAMESPACE SECONDS
set -euo pipefail
ns=${1:?usage: watch-scaling.sh NAMESPACE SECONDS}
duration=${2:?usage: watch-scaling.sh NAMESPACE SECONDS}
start=$SECONDS
last=""
printf '%8s  %8s  %7s  %5s\n' seconds cpu desired ready
while (( SECONDS - start < duration )); do
  cpu=$(kubectl -n "$ns" get hpa booking -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}')
  desired=$(kubectl -n "$ns" get hpa booking -o jsonpath='{.status.desiredReplicas}')
  ready=$(kubectl -n "$ns" get deployment booking -o jsonpath='{.status.readyReplicas}')
  now=$(printf '%8s  %7s  %5s' "${cpu:-?}%" "$desired" "${ready:-0}")
  [[ "$now" == "$last" ]] || printf '%8s  %s\n' "$((SECONDS - start))" "$now"
  last=$now
  sleep 1
done
