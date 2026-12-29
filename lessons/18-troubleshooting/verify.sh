#!/usr/bin/env bash
# Breaks every case as the chapter describes, checks the symptom, applies the described fix and checks that it helped.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-18

# The node experiment stops the kubelet on one worker. Always start it again, whatever happens.
node=$(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[-1:].metadata.name}')
trap 'docker exec "$node" systemctl start kubelet; kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null' EXIT

until_true() { local end=$((SECONDS + $1)); shift; until "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || return 1; sleep 1; done; }
contains() { local text=$1; shift; [[ "$("$@" 2>&1)" == *"$text"* ]]; }
pod() { k get pod -l "app=$1" -o json | jq -r "[.items[] | select(.metadata.deletionTimestamp == null)][0]$2"; }
events() { k events --no-headers | grep "/$1-"; }
ready() { k rollout status "deployment/$1" --timeout=120s; }
ask() { k exec tools -- wget -qO- -T 3 "$1"; }
refused() { contains "Connection refused" ask "http://$1/"; }
slice() { k get endpointslices -l "kubernetes.io/service-name=$1" -o jsonpath="{.items[0]$2}"; }
kiosk() { k exec deployment/kiosk -- wget -qO- -T 3 "$1"; }
patch() { k patch "$1" "$2" --type=json -p "[{\"op\":\"replace\",\"path\":\"$3\",\"value\":$4}]" >/dev/null; }
container=/spec/template/spec/containers/0

k apply -f manifests/tools.yaml >/dev/null
for n in 1 2 3 4 5 6 7 8 9; do k apply -f "manifests/case-$n.yaml" >/dev/null; done
k apply -f manifests/broken.yaml >/dev/null
k wait --for=condition=Ready pod/tools --timeout=120s >/dev/null
for name in weather maps booking kiosk; do ready "$name" >/dev/null; done

check "case 1: no Pod exists, and the ReplicaSet says why" until_true 60 contains 'serviceaccount "timetable" not found' events timetable
k create serviceaccount timetable >/dev/null
k rollout restart deployment/timetable >/dev/null
check "case 1: fixed" ready timetable

check "case 2: Pending, not enough CPU" until_true 60 contains "Insufficient cpu" events tickets
k set resources deployment/tickets --requests=cpu=200m >/dev/null
check "case 2: fixed" ready tickets

check "case 3: the image tag is not found" until_true 90 contains "1.37.0-l: not found" events harbour
k set image deployment/harbour harbour=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 >/dev/null
check "case 3: fixed" ready harbour

check "case 4: exits with code 1" until_true 60 contains 1 pod checkin '.status.containerStatuses[0] | (.state.terminated // .lastState.terminated).exitCode'
check "case 4: the log names the variable" contains '"variable":"STARTUP_SECONDS","value":"2s"' k logs deployment/checkin
k set env deployment/checkin STARTUP_SECONDS=2 >/dev/null
check "case 4: fixed" ready checkin

check "case 5: OOMKilled with code 137" until_true 60 contains "OOMKilled 137" pod report \
  '.status.containerStatuses[0] | (.state.terminated // .lastState.terminated) | "\(.reason) \(.exitCode)"'
k set resources deployment/report --limits=memory=128Mi >/dev/null
check "case 5: fixed" until_true 90 contains "report finished" k logs deployment/report

check "cases 6, 7 and 8 look the same to a customer" bash -c "$(declare -f k ask contains refused); NS=$NS; refused prices && refused weather && refused maps"
check "case 6: the address is listed, but not ready" equals "8080 false" slice prices "['ports'][0].port} {.items[0].endpoints[0].conditions.ready"
check "case 7: the Service has no addresses" equals "" slice weather "['endpoints'][*].addresses"
check "case 8: ready address, wrong port" equals "80 true" slice maps "['ports'][0].port} {.items[0].endpoints[0].conditions.ready"
patch deployment prices "$container/readinessProbe/httpGet/port" 8080
k set selector service/weather app=weather >/dev/null
patch service maps /spec/ports/0/targetPort 8080
ready prices >/dev/null
for name in prices weather maps; do check "$name: fixed" until_true 30 ask "http://$name/"; done

check "case 9: the name does not resolve" contains "bad address" kiosk http://booking/
check "case 9: the address works" kiosk "http://$(k get service booking -o jsonpath='{.spec.clusterIP}')/"
k apply -f manifests/case-9-fixed-policy.yaml >/dev/null
check "case 9: fixed" until_true 30 kiosk http://booking/

check "final case, first fault: a missing ConfigMap key" until_true 30 contains "couldn't find key greeting" events lounge
patch deployment lounge "$container/env/0/valueFrom/configMapKeyRef/key" '"GREETING"'
check "final case, second fault: restarts with exit code 0" \
  until_true 90 contains 0 k get pod -l app=lounge -o jsonpath='{.items[*].status.containerStatuses[0].lastState.terminated.exitCode}'
patch deployment lounge "$container/livenessProbe/httpGet/path" '"/healthz"'
check "final case: the Pod becomes ready" ready lounge
check "final case, third fault: still refused" refused lounge
patch service lounge /spec/ports/0/targetPort '"http"'
check "final case: fixed" until_true 30 contains "Welcome to the lounge" ask http://lounge/

k scale deployment/booking --replicas=4 >/dev/null
ready booking >/dev/null
on_node() { k get pod -l app=booking -o json | jq -r "[.items[] | select(.spec.nodeName == \"$node\")][0]$1"; }
node_ready() { kubectl get node "$node" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'; }
not_serving() { [[ -z "$(k get endpointslices -l kubernetes.io/service-name=booking -o json | jq -r ".items[].endpoints[] | select(.nodeName == \"$node\" and .conditions.ready) | .addresses[0]")" ]]; }
docker exec "$node" systemctl stop kubelet
check "node: Ready becomes Unknown when the kubelet stops" until_true 90 equals Unknown node_ready
check "node: its Pods still say Running" equals Running on_node .status.phase
check "node: but the Service no longer uses them" until_true 15 not_serving
docker exec "$node" systemctl start kubelet
check "node: starting the kubelet brings it back" until_true 60 equals True node_ready

finish
