#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-12

read -r first second <<<"$(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[0].metadata.name} {.items[1].metadata.name}')"

cleanup() {
  kubectl uncordon "$second" >/dev/null
  kubectl label node "$second" disk- >/dev/null
  kubectl taint node "$second" dedicated- >/dev/null 2>&1
  for node in "$first" "$second"; do
    kubectl patch node "$node" --subresource=status --type=json \
      -p '[{"op":"remove","path":"/status/capacity/ferry.example~1berth"}]' >/dev/null 2>&1
  done
  kubectl delete -f manifests/priorities.yaml --ignore-not-found >/dev/null
  kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null
}
trap cleanup EXIT

fails() { ! "$@"; }
ready() { k rollout status "deployment/$1" --timeout="${2:-120s}"; }
phase() { k get pod "$1" -o jsonpath='{.status.phase}'; }
runs() { k wait --for=condition=Ready "pod/$1" --timeout=60s; }
on() { k get pod -l "app=$1" --field-selector="spec.nodeName=$2,status.phase=Running" -o json | jq '[.items[] | select(.metadata.deletionTimestamp == null)] | length'; }
pending() { k get pod -l "app=$1" --field-selector=status.phase=Pending -o jsonpath='{.items[0].metadata.name}'; }
explains() { # explains TEXT POD: wait until the Pod's events contain TEXT
  for _ in $(seq 20); do says "$1" k describe pod "$2" >/dev/null && return; sleep 1; done
  k describe pod "$2"
  return 1
}
evict() { # ask for permission to remove a Pod, as "kubectl drain" does
  echo "{\"apiVersion\":\"policy/v1\",\"kind\":\"Eviction\",\"metadata\":{\"name\":\"$1\",\"namespace\":\"$NS\"}}" |
    kubectl create --raw "/api/v1/namespaces/$NS/pods/$1/eviction" -f -
}

# Must and rather
k apply -f manifests/fast-disk.yaml >/dev/null
check "a preference does not block a Pod" runs rather
check "a requirement does" explains "didn't match Pod's node affinity/selector" must
kubectl label node "$second" disk=ssd >/dev/null
check "labelling a node lets the Pod run" runs must
kubectl label node "$second" disk- >/dev/null
sleep 3
check "removing the label does not move it" equals Running phase must
k delete pod must rather --now >/dev/null

# Taints
kubectl taint node "$second" dedicated=reports:NoSchedule >/dev/null
k create deployment stranger --image=ferry/booking:v1 --replicas=4 >/dev/null
ready stranger >/dev/null
check "a taint keeps strangers away" equals 0 on stranger "$second"
kubectl taint node "$second" dedicated- >/dev/null
k delete deployment stranger --wait >/dev/null

# Spreading
k apply -f manifests/spread-naive.yaml >/dev/null
check "the naive spread leaves a Pod Pending" fails ready booking 10s
check "because of the spread rule" explains "didn't match pod topology spread constraints" "$(pending booking)"
k apply -f manifests/booking.yaml >/dev/null
check "honouring taints fixes it" ready booking
sleep 6
check "two Pods on the first worker" equals 2 on booking "$first"
check "and two on the second" equals 2 on booking "$second"

# Nobody moves a running Pod
kubectl cordon "$second" >/dev/null
k delete pod -l app=booking --field-selector="spec.nodeName=$second" --wait >/dev/null
ready booking >/dev/null
kubectl uncordon "$second" >/dev/null
sleep 5
check "Pods do not move back by themselves" equals 0 on booking "$second"
k rollout restart deployment/booking >/dev/null
ready booking >/dev/null
sleep 6
check "a restart spreads them again" equals 2 on booking "$second"

# Disruption budget
k apply -f manifests/pdb.yaml >/dev/null
k wait --for=jsonpath='{.status.disruptionsAllowed}'=1 pdb/booking --timeout=30s >/dev/null
read -r one two <<<"$(k get pod -l app=booking -o jsonpath='{.items[0].metadata.name} {.items[1].metadata.name}')"
check "the budget allows one eviction" evict "$one"
check "and refuses the next" fails evict "$two"
check "but does not stop a plain delete" k delete pod "$two" --wait=false
k delete deployment booking --wait >/dev/null

# Anti-affinity blocks its own update
k apply -f manifests/anti-affinity.yaml >/dev/null
check "one Pod per node" ready booking
k set image deployment/booking booking=ferry/booking:v2 >/dev/null
check "the update is stuck" fails ready booking 10s
k patch deployment booking -p '{"spec":{"strategy":{"rollingUpdate":{"maxSurge":0,"maxUnavailable":1}}}}' >/dev/null
check "going one down first frees a node" ready booking
k delete deployment booking --wait >/dev/null

# Priority
for node in "$first" "$second"; do
  kubectl patch node "$node" --subresource=status --type=merge -p '{"status":{"capacity":{"ferry.example/berth":"2"}}}' >/dev/null
done
for node in "$first" "$second"; do
  kubectl wait --for=jsonpath='{.status.allocatable.ferry\.example/berth}'=2 "node/$node" --timeout=60s >/dev/null
done
k apply -f manifests/priorities.yaml -f manifests/reports.yaml >/dev/null
check "four reports take all four berths" ready reports
k create pdb reports --selector=app=reports --min-available=4 >/dev/null
k wait --for=jsonpath='{.status.expectedPods}'=4 pdb/reports --timeout=30s >/dev/null
k apply -f manifests/checkin.yaml >/dev/null
check "check-in gets a berth at once" runs checkin
check "by removing a report, against its budget" k wait --for=jsonpath='{.status.currentHealthy}'=3 pdb/reports --timeout=30s
check "the replaced report has to wait" explains "preemptionPolicy=Never" "$(pending reports)"
k delete deployment reports --wait=false >/dev/null

# Exercise
kubectl label node "$second" disk=ssd >/dev/null
kubectl taint node "$second" dedicated=reports:NoSchedule >/dev/null
k apply -f manifests/broken.yaml >/dev/null
check "the exercise is broken as intended" explains "had untolerated taint" night-report
k delete pod night-report --now >/dev/null
sed 's/value: report$/value: reports/' manifests/broken.yaml | k apply -f - >/dev/null
check "the solution works" runs night-report

finish
