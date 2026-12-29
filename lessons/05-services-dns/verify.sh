#!/usr/bin/env bash
# Runs the whole lesson in its own namespaces and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-05
trap 'kubectl delete namespace "$NS" "$NS-other" --ignore-not-found --wait=false >/dev/null' EXIT
kubectl delete namespace "$NS-other" --ignore-not-found --wait >/dev/null
kubectl create namespace "$NS-other" >/dev/null

image=quay.io/curl/curl:8.17.0
from_client() { k exec client -- sh -c "$1"; }
pods_that_answered() { from_client "$1 | grep -o 'booking-[a-z0-9-]*' | sort -u | wc -l"; }
curl_exit() { from_client "curl -s -m 3 -o /dev/null $1; echo \$?"; }
endpoints() { k get endpointslices -l "kubernetes.io/service-name=$1" -o jsonpath='{.items[*].endpoints[*].addresses[0]}' | wc -w; }
addresses() { from_client "nslookup -type=a $1.$NS.svc.cluster.local" | grep -c '^Address: '; }
other() { kubectl --namespace "$NS-other" exec client -- curl -s -m 8 "$1"; }
short_name_fails() { ! other http://booking/; }
qualified_name_works() { other "http://booking.$NS/" | grep -q '"app":"booking"'; }
every_node_answers() {
  local port address
  port=$(k get service booking-nodeport -o jsonpath='{.spec.ports[0].nodePort}')
  for address in $(kubectl get nodes -o jsonpath='{.items[*].status.addresses[?(@.type=="InternalIP")].address}'); do
    curl -s -m 5 "http://$address:$port/" | grep -q '"app":"booking"' || return 1
  done
}
no_external_address() { k get service booking-lb -o jsonpath='{.status.loadBalancer.ingress}'; }
delete_answering_pod() {
  local pod
  for _ in $(seq 20); do pod=$(curl -s -m 2 localhost:18095 | grep -o 'booking-[a-z0-9-]*') && break; sleep 0.5; done
  k delete pod "$pod" --wait
  curl -s -m 5 localhost:18095
}
forward_dies_with_pod() {
  delete_answering_pod >/dev/null 2>&1 &
  says 'lost connection to pod' timeout 60 kubectl --namespace "$NS" port-forward service/booking 18095:80
}

k apply -f manifests/booking.yaml -f manifests/more-services.yaml >/dev/null
k run client --image="$image" --restart=Never --command -- sleep 3600 >/dev/null
kubectl --namespace "$NS-other" run client --image="$image" --restart=Never --command -- sleep 3600 >/dev/null
check "the Deployment starts" k rollout status deployment/booking --timeout=120s
k wait --for=condition=Ready pod/client --timeout=90s >/dev/null
kubectl --namespace "$NS-other" wait --for=condition=Ready pod/client --timeout=90s >/dev/null
sleep 2

check "the EndpointSlice lists three Pods" equals 3 endpoints booking
check "the name resolves to the Service address" \
  says "Address: $(k get service booking -o jsonpath='{.spec.clusterIP}')" from_client 'nslookup -type=a booking'
check "new connections reach all three Pods" equals 3 pods_that_answered 'curl -s -H "Connection: close" "http://booking/?n=[1-300]"'
check "one kept-open connection reaches only one" equals 1 pods_that_answered 'curl -s "http://booking/?n=[1-300]"'
check "a headless name resolves to the three Pods" equals 3 addresses booking-headless
check "the short name fails in another namespace" short_name_fails
check "name.namespace works there" qualified_name_works
check "every node answers on the node port" every_node_answers
check "a load balancer never gets an address here" equals "" no_external_address
check "a port-forward dies with its Pod" forward_dies_with_pod
k rollout status deployment/booking --timeout=60s >/dev/null

k create service clusterip wrong-selector --tcp=80:8080 >/dev/null
k set selector service/wrong-selector app=bokking >/dev/null
k create service clusterip wrong-target --tcp=80:9090 >/dev/null
k set selector service/wrong-target app=booking >/dev/null
sleep 3
check "wrong selector: refused (curl exit 7)" equals 7 curl_exit http://wrong-selector/
check "wrong targetPort: refused in the same way" equals 7 curl_exit http://wrong-target/
check "only the endpoints differ: none" equals 0 endpoints wrong-selector
check "against three" equals 3 endpoints wrong-target
check "a port the Service does not have: timeout (curl exit 28)" equals 28 curl_exit http://booking:8080/

k apply -f manifests/broken.yaml >/dev/null
k rollout status deployment/tickets --timeout=60s >/dev/null
check "the exercise is broken as intended" equals 7 curl_exit http://tickets/
sed 's/app: ticket$/app: tickets/' manifests/broken.yaml | k apply -f - >/dev/null
sleep 3
check "fixing only the selector is not enough" equals 7 curl_exit http://tickets/
sed 's/app: ticket$/app: tickets/; s/targetPort: 80$/targetPort: 8080/' manifests/broken.yaml | k apply -f - >/dev/null
sleep 3
check "fixing both works" equals 0 curl_exit http://tickets/

finish
