#!/usr/bin/env bash
# Waits until the example driver lists exactly COUNT devices in the whole cluster.
# "helm --wait" is not enough: it returns when the driver Pods run, a little before they have
# replaced their ResourceSlices.   Usage: bash wait-for-devices.sh COUNT
set -euo pipefail
want=${1:?usage: wait-for-devices.sh COUNT}

# Only a node whose newest set of slices is complete counts.
listed() {
  kubectl get resourceslices --output json | jq '
    [.items[].spec | select(.driver == "gpu.example.com")]
    | group_by(.pool.name)
    | map((map(.pool.generation) | max) as $newest
        | map(select(.pool.generation == $newest))
        | if length == .[0].pool.resourceSliceCount then map(.devices // [] | length) | add else 0 end)
    | add // 0'
}

for _ in $(seq 60); do
  have=$(listed)
  if [[ "$have" == "$want" ]]; then
    echo "The driver lists $have devices."
    exit 0
  fi
  sleep 2
done
echo "Expected $want devices, but the driver lists $have after two minutes." >&2
exit 1
