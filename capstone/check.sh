#!/usr/bin/env bash
# Grades a capstone directory by what it does on a live cluster, not by what the YAML looks like.
# Usage: bash capstone/check.sh [starter|solution|PATH_TO_YOUR_DIRECTORY]
here=$(cd "$(dirname "$0")" && pwd)
source "$here/../scripts/lib.sh"

target=${1:-starter}
[[ -d "$here/$target" ]] && target="$here/$target"
[[ -d "$target" ]] || { echo "No such directory: $target"; exit 2; }

begin capstone-check
kubectl label namespace "$NS" pod-security.kubernetes.io/enforce=restricted >/dev/null

# Two test Pods: one with the label the brief allows, one without it.
test_pod() {
  k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $1
  labels: {grader: "true", $2}
spec:
  automountServiceAccountToken: false
  terminationGracePeriodSeconds: 0
  securityContext: {runAsNonRoot: true, runAsUser: 1000, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: main
      image: registry.k8s.io/e2e-test-images/busybox:1.37.0-1
      command: ["sleep", "3600"]
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}}
EOF
}
fetch() { k exec "$1" -- wget -qO- -T 3 "$2"; }

started() {
  k rollout status deployment/booking --timeout=90s && k rollout status statefulset/ledger --timeout=90s
}
spread() {
  local nodes
  nodes=$(k get pod -l app=booking --field-selector status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | wc -l)
  [[ "$nodes" -ge 2 ]] || { echo "booking runs on $nodes node(s)"; return 1; }
}
requests_set() {
  local missing
  missing=$(k get pod -l '!grader' -o jsonpath='{range .items[*].spec.containers[*]}{.resources.requests.cpu}/{.resources.requests.memory}{"\n"}{end}')
  [[ -n "$missing" ]] && ! grep -qE '^/|/$' <<<"$missing" || { echo "cpu/memory requests found: ${missing:-none}"; return 1; }
}
no_token() {
  local mounted
  mounted=$(k get pod -l '!grader' -o jsonpath='{.items[*].spec.containers[*].volumeMounts[*].mountPath}')
  [[ -n "$(k get pod -l app=booking -o name)" ]] || { echo "no booking Pods"; return 1; }
  [[ "$mounted" != *serviceaccount* ]] || { echo "an API token is mounted"; return 1; }
}
stranger_blocked() {
  local url
  for url in http://booking/ http://ledger/bookings; do
    fetch client "$url" >/dev/null || { echo "even the allowed client cannot reach $url"; return 1; }
    ! fetch stranger "$url" || { echo "a Pod without the label got an answer from $url"; return 1; }
  done
}
# Asks one booking Pod to misbehave, using the app's own admin endpoints.
a_pod() { k get pod -l app=booking --field-selector status.phase=Running -o jsonpath="{.items[*]$1}" | cut -d' ' -f1; }
tell() { k exec client -- wget -qO- -T 3 --post-data='' "http://$1:8080/admin/$2"; }
unready_leaves_rotation() {
  local name ip
  name=$(a_pod .metadata.name) ip=$(a_pod .status.podIP)
  tell "$ip" 'ready?value=false' || return 1
  k wait --for=condition=Ready=false "pod/$name" --timeout=30s || { echo "it said it was not ready, and still gets traffic"; return 1; }
  tell "$ip" 'ready?value=true' && k wait --for=condition=Ready "pod/$name" --timeout=30s
}
frozen_restarts() {
  local name ip
  name=$(a_pod .metadata.name) ip=$(a_pod .status.podIP)
  tell "$ip" hang || return 1
  for _ in $(seq 30); do
    [[ "$(k get pod "$name" -o jsonpath='{.status.containerStatuses[0].restartCount}')" -ge 1 ]] &&
      { k wait --for=condition=Ready "pod/$name" --timeout=30s; return; }
    sleep 3
  done
  echo "frozen for 90 seconds, never restarted"
  return 1
}
update_drops_nothing() {
  local log
  log=$(mktemp)
  k exec client -- sh -c '
    end=$(($(date +%s) + 20)); ok=0; failed=0
    while [ "$(date +%s)" -lt "$end" ]; do
      if wget -qO- -T 2 http://booking/ >/dev/null 2>&1; then ok=$((ok + 1)); else failed=$((failed + 1)); fi
    done
    echo "ok=$ok failed=$failed"' >"$log" 2>&1 &
  local traffic=$!
  sleep 1
  k set image deployment/booking '*=ferry/booking:v2' && k rollout status deployment/booking --timeout=90s
  wait "$traffic"
  cat "$log"
  says '"version":"v2"' fetch client http://booking/ || { echo "v2 is not answering"; return 1; }
  grep -qE '^ok=[1-9][0-9]* failed=0$' "$log"
}
bad_release_harmless() {
  k set image deployment/booking '*=ferry/booking:missing' >/dev/null || return 1
  sleep 10
  local failed=0
  for _ in 1 2 3 4 5; do fetch client http://booking/ >/dev/null || failed=$((failed + 1)); done
  k rollout undo deployment/booking >/dev/null
  k rollout status deployment/booking --timeout=90s
  echo "$failed of 5 requests failed"
  [[ $failed -eq 0 ]]
}
# Asks to evict every booking Pod at once, as draining several nodes would.
drain_limited() {
  local pods pod name evicted=0 total=0
  pods=$(k get pod -l app=booking --field-selector status.phase=Running -o name)
  for pod in $pods; do
    name=${pod#pod/}
    total=$((total + 1))
    kubectl create --raw "/api/v1/namespaces/$NS/pods/$name/eviction" -f - >/dev/null 2>&1 <<EOF && evicted=$((evicted + 1))
{"apiVersion": "policy/v1", "kind": "Eviction", "metadata": {"name": "$name"}}
EOF
  done
  k rollout status deployment/booking --timeout=90s >/dev/null
  echo "$evicted of $total booking Pods could be evicted at the same time"
  [[ "$evicted" -ge 1 && "$evicted" -lt "$total" ]]
}
bookings_survive() {
  k exec client -- wget -qO- -T 3 --post-data='' 'http://ledger/bookings?name=Ana' || return 1
  k delete pod -l app=ledger --wait
  k rollout status statefulset/ledger --timeout=90s
  says Ana fetch client http://ledger/bookings || { echo "Ana's booking is gone"; return 1; }
}
nightly_runs() {
  local schedule
  schedule=$(k get cronjob nightly -o jsonpath='{.spec.schedule}') || return 1
  [[ "$schedule" =~ ^30\ 0?2\ \*\ \*\ \*$ ]] || { echo "schedule is '$schedule'"; return 1; }
  k create job --from=cronjob/nightly nightly-now && k wait --for=condition=Complete job/nightly-now --timeout=60s
}

echo "Checking $target"
k apply -f "$target" >/dev/null || echo "Some files could not be applied."
test_pod client "access: booking"
test_pod stranger "access: none"
k wait --for=condition=Ready pod/client pod/stranger --timeout=60s >/dev/null

check "booking and ledger start under the restricted security level" started
check "the nightly batch is planned for 02:30 and completes" nightly_runs
check "booking runs on at least two nodes" spread
check "every container states what it needs" requests_set
check "no Pod carries an API token it does not use" no_token
check "only labelled clients can connect" stranger_blocked
check "a Pod that is not ready gets no traffic" unready_leaves_rotation
check "a frozen Pod is restarted" frozen_restarts
check "an update under traffic drops nothing" update_drops_nothing
check "a broken release does not hurt users" bad_release_harmless
check "maintenance can remove some Pods, never all" drain_limited
check "bookings survive losing the ledger Pod" bookings_survive
finish
