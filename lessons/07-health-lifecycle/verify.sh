#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-07

client() { k exec client -- "$@"; }
address() { k get pod "$1" -o jsonpath='{.status.podIP}'; }
post() { client wget -qO- --post-data= "http://$1:8080$2"; }
restarts() { k get pod "$1" -o jsonpath='{.status.containerStatuses[0].restartCount}'; }
ready() { k get pod "$1" -o jsonpath='{.status.containerStatuses[0].ready}'; }
last_exit() { k get pod "$1" -o jsonpath='{.status.containerStatuses[0].lastState.terminated.exitCode}'; }
serving() { k get endpointslice -l kubernetes.io/service-name=booking -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' | grep -c .; }
until_equals() {
  local end=$((SECONDS + $1)); shift
  until equals "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || { equals "$@"; return 1; }; sleep 1; done
}
restarted() { local end=$((SECONDS + $2)); until [[ "$(restarts "$1")" -gt 0 ]]; do [[ $SECONDS -lt $end ]] || return 1; sleep 1; done; }
# stop_during_request POD: deletes the Pod one second into a nine second request; succeeds if the request does.
stop_during_request() {
  client wget -qO- -T 20 "http://$(address "$1"):8080/work?ms=9000" & local request=$!
  sleep 1
  k delete pod "$1" --wait=false >/dev/null
  wait "$request"
}
dropped() { ! stop_during_request "$1"; }
seconds_to_stop() { local start=$SECONDS; k delete pod "$1" --wait >/dev/null; echo $((SECONDS - start)); }
stops_within() { [[ "$(seconds_to_stop "$1")" -le $2 ]]; }
needs_at_least() { [[ "$(seconds_to_stop "$1")" -ge $2 ]]; }
overload() {
  local result
  result=$(cat <&3)
  echo "$result" >&2
  echo "$result" | awk '
    /^with /    { part = "with" }     /^without / { part = "without" }
    $2 == "failed" { failed[part] = $1 }
    /^busy-/    { restarts[part] += $2 }
    END { exit !(restarts["with"] > 0 && restarts["without"] == 0 && failed["with"] > failed["without"]) }'
}

k apply -f manifests/client.yaml -f manifests/impatient.yaml -f manifests/broken.yaml -f manifests/booking.yaml \
  -f manifests/shutdown.yaml -f manifests/stop-signal.yaml -f manifests/grpc.yaml >/dev/null
check "a slow app starts behind its startup probe" k rollout status deployment/booking --timeout=120s
k wait --for=condition=Ready pod/client --timeout=120s >/dev/null
pod=$(k get pod -l app=booking -o jsonpath='{.items[0].metadata.name}')
check "without restarts" equals 0 restarts "$pod"

post "$(address "$pod")" "/admin/ready?value=false"
check "a failed readiness probe removes the Pod from the Service" until_equals 20 2 serving
check "and does not restart it" equals 0 restarts "$pod"
post "$(address "$pod")" "/admin/ready?value=true"
check "it returns when the probe passes" until_equals 20 3 serving
post "$(address "$pod")" "/admin/hang"
check "a failed liveness probe restarts the container" restarted "$pod" 60
check "and the exit looks like a success" equals 0 last_exit "$pod"
check "an impatient liveness probe never lets the app start" restarted impatient 60
check "the exercise is broken as intended" restarted never-ready 60

k wait --for=condition=Ready pod/patient pod/hasty pod/squeezed pod/deaf pod/listening pod/grpc --timeout=120s >/dev/null
check "a graceful stop finishes the open request" stop_during_request patient
check "a short grace period drops it" dropped hasty
check "a preStop pause that uses the whole grace period drops it" dropped squeezed
check "the stop signal comes from the Pod" equals SIGINT k get pod listening -o jsonpath='{.status.containerStatuses[0].stopSignal}'

# The load test takes about two minutes, so it runs beside the next checks. Its result is read at the end.
k delete deployment booking --wait=false >/dev/null
exec 3< <(bash overload-test.sh "$NS" 200 30 2>&1)

check "an app that understands the signal stops quickly" stops_within listening 6
check "an app that ignores it is killed after the grace period" needs_at_least deaf 10

client wget -qO- "http://$(address grpc):8080/make-not-serving" >/dev/null
check "a gRPC probe reads the health answer" until_equals 15 false ready grpc
check "and the liveness one restarts it" restarted grpc 40

check "under load, a strict liveness probe loses more requests" overload

finish
