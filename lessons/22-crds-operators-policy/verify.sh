#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
source ../../cluster/versions.env

others=$(kubectl get ferryroutes --all-namespaces --no-headers 2>/dev/null | grep -v '^verify-22 ')
if [[ -n "$others" ]]; then
  echo "This check removes the FerryRoute type, and these routes still exist. Clean up lesson 22 first."
  echo "$others"
  exit 1
fi

# Routes first: without its finalizer handled, a route would keep its namespace from being deleted.
clean() {
  for route in $(kubectl --namespace verify-22 get ferryroutes --output name 2>/dev/null); do
    kubectl --namespace verify-22 patch "$route" --type=merge --patch '{"metadata":{"finalizers":null}}'
  done
  kubectl delete namespace verify-22 ferry-operator --ignore-not-found --wait="$1"
  kubectl delete --ignore-not-found --filename manifests/crd.yaml --filename manifests/two-versions.yaml \
    --filename manifests/image-policy.yaml --filename manifests/team-label.yaml \
    --filename manifests/broken.yaml --filename manifests/webhook-down.yaml
  kubectl delete --ignore-not-found clusterrole,clusterrolebinding ferry-route-controller
}
clean true >/dev/null 2>&1
begin verify-22
trap 'clean false >/dev/null 2>&1' EXIT
kubectl label namespace "$NS" ferry.example/images=pinned team=harbour >/dev/null

route() { printf 'apiVersion: ferry.example/v1\nkind: FerryRoute\nmetadata: {name: %s}\nspec: %s\n' "$1" "$2" | k create --filename=-; }
# refused TEXT command...: succeeds when the command fails and says TEXT.
refused() {
  local text=$1 output
  shift
  if output=$("$@" 2>&1); then echo "was accepted: $output"; return 1; fi
  grep -qF -- "$text" <<<"$output" || { echo "$output"; return 1; }
}
# within SECONDS command...: retries until the command succeeds.
within() {
  local end=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [[ $SECONDS -lt $end ]] || { "$@"; return 1; }
    sleep 1
  done
}
version_of() { k get deployment harbour-island -o jsonpath='{.metadata.uid}/{.metadata.resourceVersion}'; }
reconciled() { kubectl --namespace ferry-operator logs deployment/route-controller | grep -q "$NS/harbour-island: reconciled"; }
controller() {
  kubectl --namespace ferry-operator scale deployment route-controller --replicas="$1" >/dev/null
  if [[ $1 == 0 ]]; then
    kubectl --namespace ferry-operator wait --for=delete pod --selector=app=route-controller --timeout=60s >/dev/null
  else
    kubectl --namespace ferry-operator rollout status deployment/route-controller --timeout=60s >/dev/null
  fi
}
in_timetable() { kubectl --namespace ferry-operator get configmap timetable -o json | jq -e --arg key "$NS.harbour-island" '.data[$key]'; }
not() { ! "$@"; }

# The new type and its rules
kubectl apply -f manifests/crd.yaml >/dev/null
kubectl wait --for=condition=Established crd/ferryroutes.ferry.example --timeout=30s >/dev/null
check "a route between one and the same port is refused" refused "two different ports" route loop '{from: Harbour, to: Harbour}'
check "too many sailings for the boats are refused" refused "at most 12 sailings" route busy '{from: Harbour, to: Island, sailingsPerDay: 20}'
check "a misspelt field is refused" refused 'unknown field "spec.baots"' route typo '{from: Harbour, to: Island, baots: 2}'

# The controller
docker build --quiet --tag ferry/route-controller:v1 controller >/dev/null
kind load docker-image --name "$CLUSTER_NAME" ferry/route-controller:v1 >/dev/null 2>&1
k apply -f manifests/route.yaml >/dev/null
check "without a controller a route is only data" equals "" k get deployment -o name
kubectl apply -f manifests/controller.yaml >/dev/null
check "the controller makes the route ready" k wait --for=condition=Ready ferryroute/harbour-island --timeout=90s
check "the route owns the Deployment" equals FerryRoute \
  k get deployment harbour-island -o jsonpath='{.metadata.ownerReferences[0].kind}'
check "the route is in the shared timetable" in_timetable
check "the ports of a route cannot change" refused "cannot change" \
  k patch ferryroute harbour-island --type=merge -p '{"spec":{"to":"Lighthouse"}}'

before=$(version_of)
controller 0
controller 1
check "a restarted controller looks at every route again" within 30 reconciled
check "and changes nothing, because nothing differs" equals "$before" version_of
k scale deployment harbour-island --replicas=0 >/dev/null
check "a hand-made change to the Deployment is reverted" \
  within 20 equals 2 k get deployment harbour-island -o jsonpath='{.spec.replicas}'
k scale ferryroute harbour-island --replicas=3 >/dev/null
check "kubectl scale works on the new type" \
  within 30 equals 3 k get ferryroute harbour-island -o jsonpath='{.status.readyBoats}'

controller 0
k delete ferryroute harbour-island --wait=false >/dev/null
sleep 3
check "without its controller a deleted route stays" k get ferryroute harbour-island
check "and so does its Deployment" k get deployment harbour-island
controller 1
check "with the controller back the route goes" k wait --for=delete ferryroute/harbour-island --timeout=60s
check "its timetable line is gone" not in_timetable
check "its Deployment is garbage collected" k wait --for=delete deployment/harbour-island --timeout=60s

# Policies
kubectl apply -f manifests/image-policy.yaml -f manifests/team-label.yaml >/dev/null
check "an image without a tag is refused" within 20 refused "pin these images" k run bad --image=ferry/booking --dry-run=server
check "so is latest" refused "pin these images" k run bad --image=ferry/booking:latest
check "and a registry port is not mistaken for a tag" refused "pin these images" k run bad --image=localhost:5000/booking
# Each policy becomes active at its own moment, and a Pod is only changed while it is created.
labelled() { k run good --image=ferry/booking:v1 --dry-run=server -o jsonpath='{.metadata.labels.team}'; }
within 20 equals harbour labelled >/dev/null
check "a pinned image is accepted" k run good --image=ferry/booking:v1
check "its Pod got the team label of the namespace" equals harbour k get pod good -o jsonpath='{.metadata.labels.team}'
check "a running Pod cannot switch to an unpinned image" refused "pin these images" k set image pod/good good=ferry/booking:latest
early() { k create deployment sloppy --image=ferry/booking "$@" 2>&1 | grep "Warning: .*its Pods will be rejected"; }
within 20 early --dry-run=server >/dev/null
check "a Deployment with such an image is created with a warning" early
check "but never gets a Pod" within 20 equals FailedCreate \
  k get deployment sloppy -o jsonpath='{.status.conditions[?(@.type=="ReplicaFailure")].reason}'

kubectl apply -f manifests/broken.yaml >/dev/null
check "the exercise is broken as intended" within 20 refused "no such key: initContainers" k run ok --image=ferry/booking:v1 --dry-run=server
kubectl patch validatingadmissionpolicy init-not-root.ferry.example --type=json -p '[{"op": "replace",
  "path": "/spec/validations/0/expression",
  "value": "object.spec.?initContainers.orValue([]).all(c, c.?securityContext.?runAsNonRoot.orValue(false))"}]' >/dev/null
check "and its solution works" within 20 k run ok --image=ferry/booking:v1 --dry-run=server

# A webhook that is down
kubectl label namespace "$NS" ferry.example/webhook=demo >/dev/null
kubectl apply -f manifests/webhook-down.yaml >/dev/null
check "an absent webhook with failurePolicy Fail blocks Pods" within 20 refused "failed calling webhook" k run hook --image=ferry/booking:v1 --dry-run=server
kubectl patch validatingwebhookconfiguration absent.ferry.example --type=json \
  -p '[{"op": "replace", "path": "/webhooks/0/failurePolicy", "value": "Ignore"}]' >/dev/null
check "with Ignore they pass unchecked" within 20 k run hook --image=ferry/booking:v1 --dry-run=server

# Two versions without a converter
kubectl apply -f manifests/two-versions.yaml >/dev/null
kubectl wait --for=condition=Established crd/piers.ferry.example --timeout=30s >/dev/null
check "the old version of a renamed field is accepted" within 20 k apply -f manifests/old-pier.yaml
check "and its value is lost without an error" equals "{}" k get piers.v1beta1.ferry.example north -o jsonpath='{.spec}'

finish
