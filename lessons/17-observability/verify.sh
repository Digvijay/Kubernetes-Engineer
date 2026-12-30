#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-17

prom() { k exec deploy/prometheus -- promtool query instant http://localhost:9090 "$1" | sed 's/.*=> //; s/ @.*//'; }
firing() { [[ -n "$(prom "ALERTS{alertname=\"$1\",alertstate=\"firing\"}")" ]]; }
silent() { ! firing "$1"; }
at_least() { local value; value=$(prom "$2"); awk -v v="${value:-0}" -v m="$1" 'BEGIN { exit !(v >= m) }' || { echo "got '$value'"; return 1; }; }
# until_true SECONDS command...: waits until the command succeeds.
until_true() { local end=$((SECONDS + $1)); shift; until "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || return 1; sleep 2; done; }
from_customer() { k exec deploy/customer -- wget -qO- -T 2 "$@"; }
ip() { k get "$1" -o jsonpath='{.status.podIP}'; }
restarts() { k get pod "$1" -o jsonpath='{.status.containerStatuses[0].restartCount}'; }
restarted() { [[ "$(restarts "$1")" -ge 1 ]]; }
not_found() { [[ "$("$@" 2>&1)" == *NotFound* ]]; }
refused() { ! from_customer http://booking/; }
empty_log() { [[ -z "$(k logs chatty)" ]]; }

k apply -f manifests/booking.yaml -f manifests/prometheus.yaml -f manifests/kube-state-metrics.yaml >/dev/null
for name in booking kube-state-metrics prometheus; do
  check "$name starts" k rollout status "deployment/$name" --timeout=240s
done
check "Prometheus scrapes all three booking Pods" until_true 60 equals 3 prom 'sum(up{job="booking"})'

pod=$(k get pod -l app=booking -o jsonpath='{.items[0].metadata.name}')
k exec deploy/prometheus -- wget -qO- --post-data= "http://$(ip "pod/$pod"):8080/admin/hang" >/dev/null
k run chatty --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --restart=Never -- \
  sh -c 'yes "a line of log" | head -n 1500000; sleep 600' >/dev/null
sleep 30
check "without customers the app still counts more than one request a second" \
  at_least 1 'sum(rate(booking_requests_total[30s]))'

k apply -f manifests/customer.yaml >/dev/null
k rollout status deployment/customer --timeout=120s >/dev/null
other=$(k get pod -l app=booking -o jsonpath='{.items[1].metadata.name}')
count() { from_customer "http://$(ip "pod/$other"):8080/metrics" | awk '/^booking_requests_total/ { print $2 }'; }
before=$(count)
k exec deploy/customer -- sh -c "for i in \$(seq 50); do wget -qO- http://$(ip "pod/$other"):8080/nothing-here; done" >/dev/null 2>&1
after=$(count)
check "50 failed requests count as 50 handled requests" test "$((after - before))" -ge 50


check "a hung container is restarted" until_true 90 restarted "$pod"
check "--previous shows why it stopped" bash -c "kubectl -n $NS logs $pod --previous | grep -q 'liveness checks will now hang'"
check "after a log rotation kubectl logs can be empty" until_true 60 empty_log
k delete pod chatty --now --wait=false >/dev/null
k delete pod "$pod" --now >/dev/null
check "a deleted Pod has no logs" not_found k logs "$pod"
check "but its events are still there" bash -c "kubectl -n $NS events --for pod/$pod | grep -q Killing"

k rollout status deployment/booking --timeout=60s >/dev/null
for each in $(k get pod -l app=booking -o name); do
  from_customer --post-data= "http://$(ip "$each"):8080/admin/ready?value=false"
done
check "no Pod is ready: the availability alert fires" until_true 60 firing BookingUnavailable
check "customers are refused" refused
check "every target is still up" equals 3 prom 'sum(up{job="booking"})'
check "so the two alerts on up stay silent" bash -c "$(declare -f k prom firing silent); NS=$NS; silent BookingTargetDown && silent BookingAllTargetsGone"

k scale deployment/booking --replicas=0 >/dev/null
check "no Pods at all: absent() fires" until_true 60 firing BookingAllTargetsGone
check "while up == 0 finds nothing, once the last Pod is gone" until_true 60 silent BookingTargetDown

k scale deployment/booking --replicas=3 >/dev/null
k rollout status deployment/booking --timeout=60s >/dev/null
k apply -f manifests/broken.yaml >/dev/null
k rollout restart deployment/prometheus >/dev/null
k rollout status deployment/prometheus --timeout=60s >/dev/null
check "the exercise raises a false alarm" until_true 60 firing BookingAllTargetsGone
check "while customers are served" from_customer http://booking/

finish