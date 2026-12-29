#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-03

tools=registry.k8s.io/e2e-test-images/busybox:1.37.0-1
phase() { k get pod "$1" -o jsonpath='{.status.phase}'; }
in_order() {
  read -r prepared journal app <<<"$(k get pod booking -o jsonpath='{.status.initContainerStatuses[0].state.terminated.finishedAt} {.status.initContainerStatuses[1].state.running.startedAt} {.status.containerStatuses[0].state.running.startedAt}')"
  [[ -n "$app" && ! "$prepared" > "$journal" && ! "$journal" > "$app" ]]
}
book_on_localhost() { k exec booking -c journal -- wget -qO- --post-data= 'http://localhost:8080/bookings?name=Ana' | grep -q '"booked":"Ana"'; }
journal_saw() { sleep 2; k logs booking -c journal | grep -q '"name":"Ana"'; }
debug_sees_app() {
  k debug booking --image="$tools" --target=booking --profile=general --container=look --attach=false -- sh -c 'ps; ls /proc/1/root/data; sleep 300' >/dev/null 2>&1
  for _ in $(seq 20); do k logs booking -c look 2>/dev/null | grep -q bookings.jsonl && break; sleep 1; done
  says ' /booking' k logs booking -c look && says bookings.jsonl k logs booking -c look
}
same_pod_new_image() {
  local before after
  before=$(k get pod booking -o jsonpath='{.metadata.uid}{.status.podIP}')
  k set image pod/booking booking=ferry/booking:v2 >/dev/null
  k wait --for=jsonpath='{.status.containerStatuses[0].restartCount}'=1 pod/booking --timeout=60s >/dev/null
  k wait --for=condition=Ready pod/booking --timeout=30s >/dev/null
  after=$(k get pod booking -o jsonpath='{.metadata.uid}{.status.podIP}')
  [[ "$before" == "$after" ]] && k exec booking -c journal -- wget -qO- http://localhost:8080/ | grep -q '"version":"v2"' &&
    k exec booking -c journal -- wget -qO- http://localhost:8080/bookings | grep -q Ana
}
waits_grow() {
  k wait --for=jsonpath='{.status.containerStatuses[0].restartCount}'=3 pod/crash-loop --timeout=90s >/dev/null
  mapfile -t starts < <(k logs crash-loop)
  echo "gaps: $((starts[1] - starts[0])) $((starts[2] - starts[1])) $((starts[3] - starts[2]))"
  [[ $((starts[1] - starts[0])) -lt 8 && $((starts[2] - starts[1])) -ge 10 && $((starts[3] - starts[2])) -ge 20 ]]
}
port_taken() {
  for _ in $(seq 20); do k logs preview -c next 2>/dev/null | grep -q 'address already in use' && return; sleep 1; done
  return 1
}

k apply -f manifests/booking.yaml -f manifests/crash-loop.yaml -f manifests/endings.yaml -f manifests/helpers.yaml -f manifests/broken.yaml >/dev/null
check "the Pod with three containers becomes ready" k wait --for=condition=Ready pod/booking --timeout=120s
check "its containers started in order" in_order
check "containers share the network" book_on_localhost
check "and the volume" journal_saw
check "exec fails: the image has no shell" says '"sh": executable file not found' k exec booking -c booking -- sh
check "a debug container sees the process and its files" debug_sees_app
check "a debug container cannot be removed" says 'may not be removed' \
  k patch pod booking --subresource=ephemeralcontainers --type=json -p '[{"op":"remove","path":"/spec/ephemeralContainers/0"}]'
check "most of a running Pod cannot be changed" says 'pod updates may not change fields other than' \
  k set env pod/booking GREETING=Hi
check "the image can: same Pod, same address, data kept" same_pod_new_image

check "a batch that succeeds ends as Succeeded" k wait --for=jsonpath='{.status.phase}'=Succeeded pod/batch-ok --timeout=60s
check "one that fails ends as Failed" k wait --for=jsonpath='{.status.phase}'=Failed pod/batch-fails --timeout=60s
check "one that is retried forever still says Running" equals Running phase batch-retries
check "a native sidecar lets the Pod finish" k wait --for=jsonpath='{.status.phase}'=Succeeded pod/helper-as-sidecar --timeout=60s
check "an ordinary second container does not" equals Running phase helper-as-container
check "the wait between restarts grows" waits_grow

check "the exercise is broken as intended" port_taken
k delete pod preview --now >/dev/null
sed 's|image: ferry/booking:v2|&\n      env: [{name: PORT, value: "8081"}]|' manifests/broken.yaml | k apply -f - >/dev/null
check "and its solution works" k wait --for=condition=Ready pod/preview --timeout=60s

k delete pod batch-ok >/dev/null
sleep 5
check "nothing replaces a deleted bare Pod" equals "" k get pod batch-ok --ignore-not-found -o name

finish
