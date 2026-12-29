#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-09

cleanup() {
  [[ -z "${cordoned:-}" ]] || kubectl uncordon "$cordoned" >/dev/null
  kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null
  [[ -z "${kept:-}" ]] || kubectl delete pv "$kept" --ignore-not-found --wait=false >/dev/null
}
trap cleanup EXIT

ask() { k exec client -- wget -qO- -T 5 "$@"; }
book() { ask --post-data= "http://$1/bookings?name=$2" >/dev/null; }
has() { says "\"$2\"" ask "http://$1/bookings"; }
has_not() { ask "http://$1/healthz" >/dev/null && ! has "$1" "$2"; }
ready() { k rollout status "$1" --timeout=120s; }
fails() { ! "$@"; }
explains() { # explains TEXT POD: wait until the Pod's events contain TEXT
  for _ in $(seq 20); do says "$1" k describe pod "$2" >/dev/null && return; sleep 1; done
  k describe pod "$2"
  return 1
}
first_pod() { k get pod -l app=booking --field-selector=status.phase!=Succeeded -o jsonpath='{.items[0].metadata.name}'; }
started() { k get pod "$1" -o jsonpath='{.status.startTime}'; }

k run client --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --restart=Never -- sleep 3600 >/dev/null
k wait --for=condition=Ready pod/client --timeout=120s >/dev/null

# An emptyDir belongs to the Pod
k apply -f manifests/emptydir.yaml >/dev/null
ready deployment/booking >/dev/null
book booking Ana
check "a booking is stored in the emptyDir" has booking Ana
k delete pod -l app=booking --wait >/dev/null
ready deployment/booking >/dev/null
check "it is gone after the Pod is replaced" has_not booking Ana
k delete -f manifests/emptydir.yaml --wait >/dev/null

# A claim outlives the Pod
k apply -f manifests/claim.yaml >/dev/null
check "the claim waits for its first Pod" equals Pending k get pvc booking-data -o jsonpath='{.status.phase}'
k apply -f manifests/booking.yaml >/dev/null
check "the app starts with the claim" ready deployment/booking
check "the claim is now bound" equals Bound k get pvc booking-data -o jsonpath='{.status.phase}'
book booking Ana
k delete pod -l app=booking --wait >/dev/null
ready deployment/booking >/dev/null
check "the booking survives a replaced Pod" has booking Ana

# ReadWriteOnce means one node, not one Pod
k scale deployment booking --replicas=2 >/dev/null
check "two Pods share a ReadWriteOnce claim" ready deployment/booking
node=$(k get pod -l app=booking -o jsonpath='{.items[*].spec.nodeName}' | tr ' ' '\n' | sort -u)
check "because both are on one node" equals 1 wc -w <<<"$node"
k scale deployment booking --replicas=1 >/dev/null

check "local-path cannot expand a claim" says "must support resize" \
  k patch pvc booking-data -p '{"spec":{"resources":{"requests":{"storage":"1Gi"}}}}'

# The data is on one node
cordoned=$node
kubectl cordon "$node" >/dev/null
k delete pod -l app=booking --wait >/dev/null
check "without its node, the Pod cannot start" explains "didn't match PersistentVolume's node affinity" "$(first_pod)"
kubectl uncordon "$node" >/dev/null
cordoned=
check "it starts when the node is back" ready deployment/booking

# Deleting and rescuing
volume=$(k get pvc booking-data -o jsonpath='{.spec.volumeName}')
kubectl patch pv "$volume" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}' >/dev/null
kept=$volume
k delete pvc booking-data --wait=false >/dev/null
check "a claim in use is not removed" has booking Ana
k delete deployment booking --wait >/dev/null
k wait --for=delete pvc/booking-data --timeout=60s >/dev/null
check "Retain keeps the volume" kubectl wait --for=jsonpath='{.status.phase}'=Released "pv/$volume" --timeout=30s
kubectl patch pv "$volume" --type=json -p '[{"op":"remove","path":"/spec/claimRef"}]' >/dev/null
sed "s/^spec:/spec:\n  volumeName: $volume/" manifests/claim.yaml | k apply -f - >/dev/null
k apply -f manifests/booking.yaml >/dev/null
ready deployment/booking >/dev/null
check "a new claim gets the old booking back" has booking Ana
kubectl patch pv "$volume" -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}' >/dev/null
k delete -f manifests/booking.yaml -f manifests/claim.yaml --wait >/dev/null
check "Delete removes the volume" kubectl wait --for=delete "pv/$volume" --timeout=60s

# StatefulSet
k apply -f manifests/kiosks.yaml >/dev/null
check "three kiosks start" ready statefulset/kiosk
for i in 0 1 2; do book "kiosk-$i.kiosk:8080" "customer-at-$i"; done
check "each kiosk has its own name and its own data" has kiosk-1.kiosk:8080 customer-at-1
check "and does not see its neighbour's" has_not kiosk-1.kiosk:8080 customer-at-0
k scale statefulset kiosk --replicas=1 >/dev/null
k wait --for=delete pod/kiosk-2 pod/kiosk-1 --timeout=60s >/dev/null 2>&1
check "scaling down keeps the claim" k get pvc data-kiosk-2
k scale statefulset kiosk --replicas=3 >/dev/null
ready statefulset/kiosk >/dev/null
sleep 2
check "scaling up gives kiosk-2 its data back" has kiosk-2.kiosk:8080 customer-at-2
k set image statefulset/kiosk booking=ferry/booking:v2 >/dev/null
check "an update finishes" ready statefulset/kiosk
newest_first() { [[ "$(started kiosk-2)" < "$(started kiosk-1)" && "$(started kiosk-1)" < "$(started kiosk-0)" ]]; }
check "and went from the highest number to the lowest" newest_first

# PostgreSQL
sql() { k exec ledger-0 -- psql -U postgres -Atc "$1"; }
k apply -f manifests/postgres.yaml >/dev/null
check "PostgreSQL starts" k rollout status statefulset/ledger --timeout=180s
sql "create table fares (route text, pence int); insert into fares values ('Harbour to Island', 1250)" >/dev/null
k run second --image=ferry/booking:v1 --overrides='{"spec":{"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"data-ledger-0"}}]}}' >/dev/null
check "ReadWriteOncePod refuses a second Pod" explains "ReadWriteOncePod access mode already in-use" second
k delete pod second --now >/dev/null
k delete pod ledger-0 --wait >/dev/null
k rollout status statefulset/ledger --timeout=120s >/dev/null
check "the table survives a replaced Pod" equals "Harbour to Island|1250" sql "select * from fares"

# Exercise
k apply -f manifests/broken.yaml >/dev/null
check "the exercise is broken as intended" fails k rollout status statefulset/lockers --timeout=8s
check "because the class does not exist" says '"fast" not found' k describe pvc data-lockers-0
k delete statefulset lockers --wait >/dev/null
k delete pvc data-lockers-0 --wait >/dev/null
sed 's/storageClassName: fast/storageClassName: standard/' manifests/broken.yaml | k apply -f - >/dev/null
check "the solution works" ready statefulset/lockers

finish
