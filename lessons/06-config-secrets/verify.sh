#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-06

in_reader() { k exec reader -- "$@"; }
greetings() { in_reader sh -c 'for i in $(seq 1 40); do wget -qO- http://booking/; done' | grep -o '"greeting":"[^"]*"' | cut -d'"' -f4 | sort -u; }
set_greeting() { k patch configmap booking-config --type merge -p "{\"data\":{\"GREETING\":\"$1\"}}" >/dev/null; }
# until_equals SECONDS EXPECTED command [args...]
until_equals() {
  local end=$((SECONDS + $1)); shift
  until equals "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || { equals "$@"; return 1; }; sleep 1; done
}
settled() { k rollout status deployment/booking --timeout=90s && until_equals 40 3 pods; }
pods() { k get pod -l app=booking --no-headers | wc -l | tr -d ' '; }
waiting_reason() { k get pod -l app=booking -o jsonpath='{.items[*].status.containerStatuses[0].state.waiting.reason}'; }
etcd_record() {
  local etcd
  etcd=$(kubectl -n kube-system get pod -l component=etcd -o jsonpath='{.items[0].metadata.name}')
  kubectl -n kube-system exec "$etcd" -- etcdctl --cacert /etc/kubernetes/pki/etcd/ca.crt \
    --cert /etc/kubernetes/pki/etcd/server.crt --key /etc/kubernetes/pki/etcd/server.key \
    get "/registry/secrets/$NS/payment" | tr -d '\0'
}
refused() { ! k patch "$1" --type merge -p '{"data":{"GREETING":"changed"}}' >/dev/null 2>&1; }

k apply -f manifests/booking.yaml -f manifests/reader.yaml >/dev/null
check "the app starts with its ConfigMap" settled
check "a Pod waits while its Secret is missing" equals Pending k get pod reader -o jsonpath='{.status.phase}'
k create secret generic payment --from-literal=token=demo-not-a-real-token >/dev/null
check "and starts once the Secret exists" k wait --for=condition=Ready pod/reader --timeout=150s
check "the app reads its greeting from the ConfigMap" equals "Welcome aboard" greetings
check "base64 is decoded without any key" equals demo-not-a-real-token \
  bash -c "kubectl -n $NS get secret payment -o jsonpath='{.data.token}' | base64 -d"
check "the Secret is readable in etcd on this cluster" says demo-not-a-real-token etcd_record

set_greeting "Winter timetable in force"
changed=$SECONDS
check "running Pods keep the old environment" equals "Welcome aboard" greetings
k delete "$(k get pod -l app=booking -o name | head -1)" --wait >/dev/null
settled >/dev/null
check "one replaced Pod gives two different greetings" equals $'Welcome aboard\nWinter timetable in force' greetings
check "the mounted file changes by itself within two minutes" until_equals 120 "Winter timetable in force" in_reader cat /etc/booking/GREETING
echo "      (it took about $((SECONDS - changed)) seconds)"
check "a subPath file does not change" equals "Welcome aboard" in_reader cat /etc/single/GREETING
check "the reader's environment does not change" equals "Welcome aboard" in_reader printenv GREETING
set_greeting "Summer timetable in force"
k annotate pod reader refreshed=now --overwrite >/dev/null
check "changing an annotation refreshes the file at once" until_equals 15 "Summer timetable in force" in_reader cat /etc/booking/GREETING

k apply -f manifests/projected.yaml >/dev/null
check "a projected volume starts" k wait --for=condition=Ready pod/projected --timeout=60s
check "and holds all four sources" k exec projected -- \
  sh -c 'cd /etc/booking && test -s routes.txt && test -s payment/token && test -s identity/token && [ "$(cat pod-name)" = projected ]'

k apply -f manifests/broken.yaml >/dev/null
check "the exercise is broken as intended" until_equals 30 CreateContainerConfigError waiting_reason

k delete deployment booking --wait >/dev/null
k delete configmap booking-config >/dev/null
until_equals 40 0 pods
work=.verify-work
rm -rf "$work" && mkdir "$work"
trap 'rm -rf .verify-work; kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null' EXIT
cp manifests/hashed/*.yaml "$work"
k apply -k "$work" >/dev/null
settled >/dev/null
sed -i 's/Welcome aboard/Winter timetable in force/' "$work/kustomization.yaml"
k apply -k "$work" >/dev/null
check "a changed setting starts a rollout with hashed names" settled
check "every Pod has the new greeting" equals "Winter timetable in force" greetings
k rollout undo deployment/booking >/dev/null 2>&1
settled >/dev/null
check "undo brings the old greeting back" equals "Welcome aboard" greetings
check "an immutable ConfigMap refuses changes" refused "$(k get configmap -o name | grep booking-config | head -1)"

finish
