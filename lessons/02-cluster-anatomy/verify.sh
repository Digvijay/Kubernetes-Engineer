#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
# It briefly stops parts of the control plane of the current kind cluster, and always puts them back.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-02

control=$(kubectl get nodes -l node-role.kubernetes.io/control-plane -o jsonpath='{.items[0].metadata.name}')
manifests=/etc/kubernetes/manifests
part_off() {
  docker exec "$control" mv "$manifests/$1.yaml" "/etc/kubernetes/$1.yaml"
  kubectl --namespace kube-system wait --for=delete "pod/$1-$control" --timeout=60s >/dev/null 2>&1
}
part_on() { docker exec "$control" sh -c "[ ! -f /etc/kubernetes/$1.yaml ] || mv /etc/kubernetes/$1.yaml $manifests/$1.yaml"; }
restore() {
  docker unpause "$control" >/dev/null 2>&1
  part_on kube-scheduler
  part_on kube-controller-manager
  kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null
}
trap restore EXIT

pending() { k get pods -l "app=$1" --field-selector=status.phase=Pending -o name | wc -l; }
events_of_pending() { k get events --field-selector "involvedObject.name=$(k get pods --field-selector=status.phase=Pending -o jsonpath='{.items[0].metadata.name}')" -o name | wc -l; }
reporters() { sleep 3; k get events -o jsonpath='{range .items[*]}{.reportingComponent}{"\n"}{end}' | sort -u | xargs; }
replicasets() { k get replicasets -l "app=$1" -o name | wc -l; }
claimed_ready() { k get deployment booking -o jsonpath='{.status.readyReplicas}'; }
pods() { k get pods -l app=booking -o name | wc -l; }
api_down() { ! k get pods --request-timeout=3s; }
no_failures() { local log; log=$(k logs client); [[ "$log" == *ok* && "$log" != *fail* ]] || { sort <<<"$log" | uniq -c; return 1; }; }
restarted() { [[ "$(docker exec "$node" crictl ps --quiet --label "io.kubernetes.pod.name=$pod")" != "$container" && -n "$(docker exec "$node" crictl ps --quiet --label "io.kubernetes.pod.name=$pod")" ]]; }
replicas() { k get deployment booking -o jsonpath='{.spec.replicas}'; }
only_namespace() { says $'\nnodes\n' kubectl api-resources --namespaced=false -o name && says $'\npods\n' kubectl api-resources --namespaced=true -o name; }

k apply --server-side -f manifests/booking.yaml >/dev/null
check "the Deployment starts" k rollout status deployment/booking --timeout=120s
check "four components reported events" equals "default-scheduler deployment-controller kubelet replicaset-controller" reporters
check "nodes are cluster-wide, Pods are namespaced" only_namespace

k scale deployment/booking --replicas=3 >/dev/null
k rollout status deployment/booking --timeout=60s >/dev/null
check "server-side apply reports the conflict" says 'conflict with "kubectl" with subresource "scale"' \
  k apply --server-side -f manifests/booking.yaml
check "and changes nothing" equals 3 replicas

part_off kube-scheduler
k scale deployment/booking --replicas=4 >/dev/null
sleep 5
check "without a scheduler the new Pod is Pending" equals 1 pending booking
check "and has no events" equals 0 events_of_pending
part_on kube-scheduler
check "the scheduler returns and places it" k rollout status deployment/booking --timeout=90s

part_off kube-controller-manager
k create deployment second --image=ferry/booking:v1 >/dev/null
k delete pods -l app=booking --wait >/dev/null
sleep 3
check "without controllers a new Deployment gets no ReplicaSet" equals 0 replicasets second
check "deleted Pods are not replaced" equals 0 pods
check "yet the Deployment still claims four ready" equals 4 claimed_ready
part_on kube-controller-manager
check "the controllers return and catch up" k wait --for=condition=Available deployment/second --timeout=120s
check "booking has its Pods again" k wait --for=condition=Ready pod -l app=booking --timeout=60s

k apply --server-side --force-conflicts -f manifests/booking.yaml >/dev/null
k scale deployment/booking --replicas=3 >/dev/null
k rollout status deployment/booking --timeout=60s >/dev/null
# By address, not by name: a DNS Pod may live on the control-plane node, which is what the chapter shows.
address=$(k get service booking -o jsonpath='{.spec.clusterIP}')
k run client --image=quay.io/curl/curl:8.17.0 --restart=Never --command -- sh -c \
  "while true; do if curl -s -m 1 -o /dev/null http://$address/; then echo ok; else echo fail; fi; sleep 0.1; done" >/dev/null
k wait --for=condition=Ready pod/client --timeout=90s >/dev/null
read -r pod node <<<"$(k get pod -l app=second -o jsonpath='{.items[0].metadata.name} {.items[0].spec.nodeName}')"
container=$(docker exec "$node" crictl ps --quiet --label "io.kubernetes.pod.name=$pod")
pid=$(docker exec "$node" crictl inspect --output go-template --template '{{.info.pid}}' "$container")
docker pause "$control" >/dev/null
check "with the control plane paused, kubectl gets no answer" api_down
docker exec "$node" kill -9 "$pid"
sleep 15
check "the kubelet restarts a killed container on its own" restarted
docker unpause "$control" >/dev/null
check "the API server answers again" kubectl wait --for=condition=Ready node --all --timeout=90s
check "no request failed meanwhile" no_failures

k apply -f manifests/broken.yaml >/dev/null
sleep 5
check "the exercise is broken as intended" equals 2 pending timetable
sed '/schedulerName/d' manifests/broken.yaml | k apply -f - >/dev/null
check "and its solution works" k rollout status deployment/timetable --timeout=60s

finish
