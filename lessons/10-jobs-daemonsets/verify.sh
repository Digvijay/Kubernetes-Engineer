#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-10
cordoned=""
trap '[[ -z "$cordoned" ]] || kubectl uncordon "$cordoned" >/dev/null; kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null' EXIT

until_equals() {
  local end=$((SECONDS + $1)); shift
  until equals "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || { equals "$@"; return 1; }; sleep 1; done
}
completed() { k wait --for=condition=Complete "job/$1" --timeout=150s; }
failed() { k wait --for=condition=Failed "job/$1" --timeout=150s; }
pods() { k get pod -l "batch.kubernetes.io/job-name=$1" --no-headers 2>/dev/null | wc -l | tr -d ' '; }
job() { k get job "$1" -o jsonpath="$2"; }
reason() { job "$1" '{.status.conditions[?(@.status=="True")].reason}' | tr ' ' '\n' | tail -1; }
refused() { ! k apply -f - 2>&1; }
jobs_of() { k get job --no-headers 2>/dev/null | grep -c "^$1-"; }
desired() { k get daemonset node-watch -o jsonpath='{.status.numberReady}'; }
watch_on() { k get pod -l app=node-watch --field-selector="spec.nodeName=$1,status.phase=Running" -o name; }
back_on() { local end=$((SECONDS + 30)); until [[ -n "$(watch_on "$1")" && "$(watch_on "$1")" != "$2" ]]; do [[ $SECONDS -lt $end ]] || return 1; sleep 1; done; }

k apply -f manifests/tickets.yaml -f manifests/failing.yaml -f manifests/give-up-early.yaml \
  -f manifests/one-bad-batch.yaml -f manifests/first-answer.yaml -f manifests/broken.yaml >/dev/null
sed 's/restartPolicy: Never/restartPolicy: OnFailure/; s/name: failing/name: failing-in-place/' manifests/failing.yaml | k apply -f - >/dev/null
sed 's/name: report/name: paused/; /startingDeadlineSeconds/d; s/"90"/"1"/; s/^spec:/spec:\n  suspend: true/' manifests/report.yaml | k apply -f - >/dev/null
created=$SECONDS

check "an unknown time zone is refused" refused <<<"$(sed 's#Europe/Oslo#Mars/Olympus#' manifests/report.yaml)"
check "all six batches finish" completed tickets
check "each batch ran once, with its own number" equals "0 1 2 3 4 5 " \
  bash -c "kubectl -n $NS logs -l batch.kubernetes.io/job-name=tickets --tail=-1 | grep finished | grep -o '\"batch\":\"[0-9]\"' | tr -dc '0-9\n' | sort | tr '\n' ' '"
check "a failure policy gives up at the first failure" failed give-up-early
check "after one Pod" equals 1 pods give-up-early
check "one bad batch does not stop the others" failed one-bad-batch
check "three batches completed" equals 0,2,3 job one-bad-batch '{.status.completedIndexes}'
check "a success policy ends the Job at the first answer" completed first-answer
check "for that reason" equals SuccessPolicy reason first-answer
check "backoffLimit 3 means four attempts" failed failing
check "four Pods to look at" equals 4 pods failing
check "restarting in place gives up too" failed failing-in-place
check "and leaves no Pod and no log" until_equals 20 0 pods failing-in-place
check "the exercise is broken as intended" equals "" job never-done '{.status.succeeded}'

k patch job tickets --type merge -p '{"spec":{"ttlSecondsAfterFinished":1}}' >/dev/null
check "a finished Job is removed after its time to live" k wait --for=delete job/tickets --timeout=30s

k apply -f manifests/node-watch.yaml >/dev/null
workers=$(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' --no-headers | wc -l | tr -d ' ')
check "a DaemonSet runs one Pod per worker" until_equals 60 "$workers" desired
k patch daemonset node-watch -p '{"spec":{"template":{"spec":{"tolerations":[{"key":"node-role.kubernetes.io/control-plane","operator":"Exists","effect":"NoSchedule"}]}}}}' >/dev/null
check "a toleration adds the control plane" until_equals 60 $((workers + 1)) desired
k rollout status daemonset/node-watch --timeout=60s >/dev/null
node=$(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o jsonpath='{.items[0].metadata.name}')
old=$(watch_on "$node")
cordoned=$node
kubectl cordon "$node" >/dev/null
k delete "$old" --wait >/dev/null
check "a cordoned node still gets its DaemonSet Pod" back_on "$node" "$old"
kubectl uncordon "$node" >/dev/null
cordoned=""

while [[ $((SECONDS - created)) -lt 65 ]]; do sleep 1; done
check "a suspended CronJob starts nothing" equals 0 jobs_of paused
k patch cronjob paused -p '{"spec":{"suspend":false}}' >/dev/null
check "and catches up as soon as it is resumed" until_equals 15 1 jobs_of paused

finish
