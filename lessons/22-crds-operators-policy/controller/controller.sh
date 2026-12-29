#!/usr/bin/env bash
# A teaching controller for FerryRoute: for each route it keeps one Deployment and one Service,
# and one line in a timetable that all routes share.
set -uo pipefail

FINALIZER=ferry.example/timetable
SYSTEM_NAMESPACE=${SYSTEM_NAMESPACE:-ferry-operator}
RESYNC_SECONDS=${RESYNC_SECONDS:-30}

log() { echo "$(date -u +%T) $*"; }

# The objects we want for one route, built only from the route itself.
desired() {
  jq '
    .metadata.name as $name
    | {app: "ferryroute", "ferry.example/route": $name} as $labels
    | [{apiVersion, kind, name: $name, uid: .metadata.uid,
        controller: true, blockOwnerDeletion: true}] as $owner
    | {apiVersion: "v1", kind: "List", items: [
        {apiVersion: "apps/v1", kind: "Deployment",
         metadata: {name: $name, labels: $labels, ownerReferences: $owner},
         spec: {
           replicas: .spec.boats,
           selector: {matchLabels: $labels},
           template: {
             metadata: {labels: $labels},
             spec: {containers: [{
               name: "booking", image: "ferry/booking:v1",
               env: [{name: "GREETING", value: "\(.spec.from) to \(.spec.to)"}],
               ports: [{containerPort: 8080}],
               readinessProbe: {httpGet: {path: "/readyz", port: 8080}, periodSeconds: 2}
             }]}}}},
        {apiVersion: "v1", kind: "Service",
         metadata: {name: $name, labels: $labels, ownerReferences: $owner},
         spec: {selector: $labels, ports: [{port: 80, targetPort: 8080}]}}]}'
}

# timetable KEY VALUE: set one line. The value null removes it. Both are safe to repeat.
timetable() {
  kubectl --namespace "$SYSTEM_NAMESPACE" patch configmap timetable --type=merge \
    --patch "$(jq -n --arg key "$1" --argjson value "$2" '{data: {($key): $value}}')" >/dev/null
}

# Make reality match one route. Safe to run at any time and any number of times.
reconcile() {
  local namespace=$1 name=$2 route ready status
  route=$(kubectl --namespace "$namespace" get ferryroute "$name" --ignore-not-found --output json) || return 1
  [[ -n "$route" ]] || return 0          # already gone, nothing to do

  if jq -e '.metadata.deletionTimestamp' <<<"$route" >/dev/null; then
    jq -e --arg f "$FINALIZER" '.metadata.finalizers // [] | index($f)' <<<"$route" >/dev/null || return 0
    timetable "$namespace.$name" null || return 1
    # Drop only our own finalizer. The version in the patch makes it fail if the route has changed.
    jq --arg f "$FINALIZER" '{metadata: {resourceVersion: .metadata.resourceVersion,
      finalizers: (.metadata.finalizers - [$f])}}' <<<"$route" |
      kubectl --namespace "$namespace" patch ferryroute "$name" --type=merge --patch-file=/dev/stdin >/dev/null || return 1
    log "$namespace/$name: removed from the timetable, deletion may continue"
    return 0
  fi

  # Put the finalizer on before creating anything that needs cleaning up.
  if ! jq -e --arg f "$FINALIZER" '.metadata.finalizers // [] | index($f)' <<<"$route" >/dev/null; then
    jq --arg f "$FINALIZER" '{metadata: {resourceVersion: .metadata.resourceVersion,
      finalizers: ((.metadata.finalizers // []) + [$f])}}' <<<"$route" |
      kubectl --namespace "$namespace" patch ferryroute "$name" --type=merge --patch-file=/dev/stdin >/dev/null || return 1
  fi

  desired <<<"$route" | kubectl --namespace "$namespace" apply --server-side --force-conflicts \
    --field-manager=ferryroute-controller --filename=- >/dev/null || return 1
  timetable "$namespace.$name" "$(jq '"\(.spec.from) to \(.spec.to), \(.spec.sailingsPerDay) sailings a day"' <<<"$route")" || return 1

  # Report what is true now. Keep the old transition time unless the answer changed.
  ready=$(kubectl --namespace "$namespace" get deployment "$name" --output jsonpath='{.status.readyReplicas}') || return 1
  status=$(jq --argjson ready "${ready:-0}" --arg now "$(date -u +%FT%TZ)" '
    (.status.conditions // [] | map(select(.type == "Ready")) | first) as $old
    | (if $ready >= .spec.boats then "True" else "False" end) as $new
    | {status: {
        observedGeneration: .metadata.generation, readyBoats: $ready,
        conditions: [{
          type: "Ready", status: $new, observedGeneration: .metadata.generation,
          reason: (if $new == "True" then "AllBoatsReady" else "WaitingForBoats" end),
          message: "\($ready) of \(.spec.boats) boats ready",
          lastTransitionTime: (if $old.status == $new then $old.lastTransitionTime else $now end)}]}}' <<<"$route")
  kubectl --namespace "$namespace" patch ferryroute "$name" --subresource=status --type=merge \
    --patch "$status" >/dev/null || return 1
  log "$namespace/$name: reconciled, ${ready:-0} boats ready"
}

# Each source prints "NAMESPACE NAME" of a route that may need attention.
watch_routes() {
  while true; do
    kubectl get ferryroutes --all-namespaces --watch --no-headers \
      --output custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name
    sleep 1
  done
}
watch_deployments() {
  while true; do
    kubectl get deployments --all-namespaces --selector=app=ferryroute --watch --no-headers \
      --output custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.labels.ferry\.example/route'
    sleep 1
  done
}
resync() {
  while sleep "$RESYNC_SECONDS"; do
    kubectl get ferryroutes --all-namespaces --no-headers \
      --output custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name
  done
}

trap 'kill 0' TERM INT
log "watching routes"
{ watch_routes & watch_deployments & resync & wait; } |
  while read -r namespace name; do
    reconcile "$namespace" "$name" </dev/null || log "$namespace/$name: failed, the next event or resync tries again"
  done
