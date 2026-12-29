#!/usr/bin/env bash
# Runs the whole lesson in its own namespaces and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-08
QUOTA_NS=verify-08-quota
trap 'kubectl delete namespace "$NS" "$QUOTA_NS" --ignore-not-found --wait=false >/dev/null' EXIT
kubectl delete namespace "$QUOTA_NS" --ignore-not-found --wait >/dev/null
kubectl create namespace "$QUOTA_NS" >/dev/null
q() { kubectl --namespace "$QUOTA_NS" "$@"; }

until_equals() {
  local end=$((SECONDS + $1)); shift
  until equals "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || { equals "$@"; return 1; }; sleep 1; done
}
phase() { k get pod "$1" -o jsonpath='{.status.phase}'; }
qos() { k get pod "$1" -o jsonpath='{.status.qosClass}'; }
running() { k get pod -l app=greedy --field-selector=status.phase=Running --no-headers | wc -l | tr -d ' '; }
seconds_taken() { k logs "$1" | awk '/^real/ { sub("m", "", $2); sub("s", "", $3); print $2 * 60 + $3 }'; }
ten_times_slower() { awk -v a="$(seconds_taken tenth-core)" -v b="$(seconds_taken no-limit)" 'BEGIN { print a " s against " b " s"; exit !(a > 3 * b) }'; }
fewer_answers() {
  local result
  result=$(bash work-test.sh "$NS")
  echo "$result" >&2
  echo "$result" | awk '{ n[$1] = $2 } END { exit !(n["capped"] < n["free"]) }'
}
refused() { ! "$@" 2>&1; }

largest=$(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[0].status.allocatable.cpu}')
k create -f manifests/greedy.yaml --dry-run=client -o yaml | sed "s/cpu: \"7\"/cpu: \"$((largest / 2 + 1))\"/" | k apply -f - >/dev/null
k scale deployment greedy --replicas=3 >/dev/null
check "requests decide what fits: two idle Pods fill two nodes" until_equals 90 2 running
check "the third waits for CPU that nobody is using" says "Insufficient cpu" \
  k get events --field-selector=reason=FailedScheduling
k delete deployment greedy --wait=false >/dev/null

k apply -f manifests/count.yaml >/dev/null
k wait --for=jsonpath='{.status.phase}'=Succeeded pod/no-limit pod/half-core pod/tenth-core --timeout=150s >/dev/null
check "a tenth of a core makes the same work several times slower" ten_times_slower
k apply -f manifests/cpu.yaml >/dev/null
k wait --for=condition=Ready pod/capped pod/free --timeout=60s >/dev/null
check "a CPU limit reduces the requests answered" fewer_answers
check "and restarts nothing" equals 0 k get pod capped -o jsonpath='{.status.containerStatuses[0].restartCount}'

k apply -f manifests/hungry.yaml >/dev/null
check "a memory limit kills" until_equals 60 OOMKilled k get pod hungry -o jsonpath='{.status.containerStatuses[0].state.terminated.reason}'

k apply -f manifests/qos.yaml >/dev/null
k wait --for=condition=Ready pod/guaranteed pod/burstable pod/besteffort --timeout=60s >/dev/null
check "equal requests and limits: Guaranteed" equals Guaranteed qos guaranteed
check "some numbers: Burstable" equals Burstable qos burstable
check "no numbers: BestEffort" equals BestEffort qos besteffort
check "BestEffort is first in line for the kernel" equals 1000 k exec besteffort -- cat /proc/1/oom_score_adj

k apply -f manifests/shared.yaml >/dev/null
k wait --for=condition=Ready pod/shared --timeout=60s >/dev/null
check "containers share the Pod's CPU limit" equals "20000 100000" k exec shared -c helper -- cat /sys/fs/cgroup/cpu.max
k patch pod shared --subresource resize --patch '{"spec":{"resources":{"requests":{"cpu":"1"},"limits":{"cpu":"1","memory":"256Mi"}}}}' >/dev/null
check "a resize reaches the running container" until_equals 60 "100000 100000" k exec shared -c helper -- cat /sys/fs/cgroup/cpu.max
check "the status reports it" until_equals 60 256Mi k get pod shared -o jsonpath='{.status.resources.limits.memory}'
check "without a restart" equals "0 0" k get pod shared -o jsonpath='{.status.containerStatuses[*].restartCount}'
check "a resize larger than the node is refused" refused k patch pod capped --subresource resize \
  --patch '{"spec":{"containers":[{"name":"booking","resources":{"requests":{"cpu":"5000"},"limits":{"cpu":"5000"}}}]}}'

q apply -f manifests/quota.yaml >/dev/null
q create deployment booking --image=ferry/booking:v1 >/dev/null
check "a quota blocks Pods that name no numbers" until_equals 30 True q get deployment booking -o jsonpath='{.status.conditions[?(@.type=="ReplicaFailure")].status}'
q apply -f manifests/limitrange.yaml >/dev/null
q rollout restart deployment booking >/dev/null
check "a LimitRange fills them in" q rollout status deployment booking --timeout=60s
check "with its default" equals 128Mi q get pod -l app=booking -o jsonpath='{.items[0].spec.containers[0].resources.limits.memory}'

k apply -f manifests/broken.yaml >/dev/null 2>&1
sleep 5
check "the exercise is broken as intended" says "no space left on device" \
  k get events --field-selector=involvedObject.name=tiny

finish
