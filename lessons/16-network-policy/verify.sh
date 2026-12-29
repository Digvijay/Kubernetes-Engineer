#!/usr/bin/env bash
# Runs the whole lesson in its own namespaces and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-16
trap 'kubectl delete namespace verify-16 verify-16-operations --ignore-not-found --wait=false >/dev/null' EXIT
kubectl delete namespace verify-16-operations --ignore-not-found --wait >/dev/null

refused() { ! "$@"; }
eventually() { # eventually SECONDS command...: retries until the command succeeds
  local end=$((SECONDS + $1)); shift
  until "$@"; do ((SECONDS < end)) || return 1; sleep 1; done
}
get() { # get POD URL [NAMESPACE]: one request with a short limit, so that a closed door is quick to notice
  kubectl --namespace "${3:-verify-16}" exec "$1" -- timeout 4 wget -qO- -T 3 "$2"
}
opens() { eventually 15 get "$@"; }
closes() { eventually 15 refused get "$@"; }
from_operations() { get "$1" http://booking.verify-16/ verify-16-operations; }

k apply -f manifests/app.yaml >/dev/null
sed 's/lesson-16/verify-16/g' manifests/operations.yaml | kubectl apply -f - >/dev/null
k wait --for=condition=Available deployment --all --timeout=90s >/dev/null
k wait --for=condition=Ready pod --all --timeout=90s >/dev/null
kubectl --namespace verify-16-operations wait --for=condition=Ready pod --all --timeout=90s >/dev/null
address=$(k get service booking -o jsonpath='{.spec.clusterIP}')

check "without policies anybody reaches payments" get stranger http://payments/
check "even from another namespace" get intern-laptop http://payments.verify-16/ verify-16-operations

k apply -f manifests/deny-all.yaml >/dev/null
check "this cluster enforces policies: deny-all closes everything" closes website "http://$address/"
sleep 6
check "the kubelet's probes still get in" equals True \
  k get pod -l app=booking -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}'

k apply -f manifests/allow-booking.yaml >/dev/null
check "with both sides open the address works" opens website "http://$address/"
check "but the name does not" refused get website http://booking/
k apply -f manifests/allow-dns.yaml >/dev/null
check "until DNS is allowed" opens website http://booking/
check "a Pod nobody mentioned stays out" refused get stranger http://booking/

sed 's/port: 8080/port: 80/' manifests/allow-booking.yaml | k apply -f - >/dev/null
check "naming the Service port instead of the Pod port closes it" closes website http://booking/
k apply -f manifests/allow-booking.yaml >/dev/null
k delete networkpolicy booking-from-website >/dev/null
check "one open side is not enough" closes website http://booking/
k apply -f manifests/allow-booking.yaml >/dev/null
check "both are" opens website http://booking/

k apply -f manifests/selectors-or.yaml >/dev/null
check "two list entries mean OR: the intern gets in" eventually 15 from_operations intern-laptop
k apply -f manifests/selectors-and.yaml >/dev/null
check "one entry with two selectors means AND: the intern does not" eventually 15 refused from_operations intern-laptop
check "and monitoring still does" from_operations monitoring

k apply -f manifests/broken.yaml >/dev/null
sleep 3
check "the exercise is broken as intended" refused get website http://payments/
sed 's/policyTypes: \[Ingress\]/policyTypes: [Egress]/;/^---/q' manifests/broken.yaml | k apply -f - >/dev/null
check "and the right policy type fixes it" opens website http://payments/

k delete networkpolicy --all >/dev/null
opens website http://booking/ >/dev/null
pod=$(k get pod -l app=booking -o jsonpath='{.items[0].status.podIP}')
conversation() {
  k exec website -- sh -c "(printf 'GET /healthz HTTP/1.1\r\nHost: b\r\n\r\n'; sleep 9
    printf 'GET /readyz HTTP/1.1\r\nHost: b\r\nConnection: close\r\n\r\n'; sleep 1) | timeout 14 nc $pod 8080"
}
survives() {
  local talk
  exec 3< <(conversation 2>&1)
  sleep 2
  k apply -f manifests/deny-all.yaml
  eventually 6 refused get website "http://$pod:8080/healthz" || return 1
  talk=$(cat <&3)
  echo "$talk"
  grep -q '^ready' <<<"$talk"
}
check "a connection that was already open survives deny-all" survives

finish
