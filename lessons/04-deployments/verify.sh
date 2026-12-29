#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-04

image() { k get deployment booking -o jsonpath='{.spec.template.spec.containers[0].image}'; }
ready() { k get deployment booking -o jsonpath='{.status.readyReplicas}'; }
no_failures() { says ' failed=0' bash traffic-test.sh "$NS"; }
stuck() { ! k rollout status deployment/booking --timeout=15s; }

k apply -f manifests/booking.yaml >/dev/null
check "the Deployment starts three Pods" k rollout status deployment/booking --timeout=120s
check "a ReplicaSet owns the Pods" equals ReplicaSet \
  k get pod -l app=booking -o jsonpath='{.items[0].metadata.ownerReferences[0].kind}'

k delete "$(k get pod -l app=booking -o name | head -1)" --wait >/dev/null
check "a deleted Pod is replaced" k rollout status deployment/booking --timeout=60s

check "three updates under traffic drop nothing" no_failures

k set image deployment/booking booking=ferry/booking:missing >/dev/null
check "a missing image stops the rollout" stuck
check "the old Pods keep serving meanwhile" equals 3 ready
k apply -f manifests/booking.yaml >/dev/null
check "applying the good file recovers" k rollout status deployment/booking --timeout=60s
check "and v1 is back" equals ferry/booking:v1 image

k apply -f manifests/broken.yaml >/dev/null
check "the exercise is broken as intended" stuck

finish
