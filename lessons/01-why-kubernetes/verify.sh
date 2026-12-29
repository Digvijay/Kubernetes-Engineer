#!/usr/bin/env bash
# Runs the whole lesson in its own namespace and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-01
trap 'docker rm --force verify-01-a verify-01-b >/dev/null 2>&1; kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null' EXIT

pods() { k get pods -l app=booking --field-selector=status.phase=Running -o name | wc -l; }
different_hosts() { [[ "$(docker exec verify-01-a /booking worker | wc -l)" == 2 && "$(docker inspect -f '{{.Config.Hostname}}' verify-01-a)" != "$(docker inspect -f '{{.Config.Hostname}}' verify-01-b)" ]]; }
fixed_kind() { sed 's/Deploymnet/Deployment/' manifests/broken.yaml; }
fixed() { fixed_kind | sed 's/replica:/replicas:/'; }
no_unstable_apis() { ! kubectl api-versions | grep -E 'alpha|beta'; }
alpha_gates_on() { kubectl get --raw /metrics | grep '^kubernetes_feature_enabled.*stage="ALPHA"' | grep -c ' 1$'; }
moves_after() { k get pods -l app=booking -o jsonpath='{.items[0].spec.tolerations[?(@.key=="node.kubernetes.io/unreachable")].tolerationSeconds}'; }

docker rm --force verify-01-a verify-01-b >/dev/null 2>&1
docker run --detach --name verify-01-a ferry/booking:v1 >/dev/null
docker run --detach --name verify-01-b ferry/booking:v1 >/dev/null
check "one image starts two separate containers" different_hosts
docker kill verify-01-a >/dev/null
sleep 5
check "a killed container stays down" equals false docker inspect -f '{{.State.Running}}' verify-01-a

k apply -f manifests/booking.yaml >/dev/null
check "the Deployment starts" k rollout status deployment/booking --timeout=120s
check "two copies run" equals 2 pods
check "applying the same file again changes nothing" equals "deployment.apps/booking unchanged" k apply -f manifests/booking.yaml
k delete "$(k get pod -l app=booking -o name | head -1)" --wait >/dev/null
check "a deleted copy is replaced" k rollout status deployment/booking --timeout=60s
check "Pods wait 300 seconds before leaving a lost node" equals 300 moves_after

check "the exercise is refused for its kind" says 'no matches for kind "Deploymnet"' k apply -f manifests/broken.yaml
check "then for its field" says 'unknown field "spec.replica"' k apply -f <(fixed_kind)
fixed | k apply -f - >/dev/null
check "the corrected file starts three copies" k wait --for=jsonpath='{.status.readyReplicas}'=3 deployment/booking --timeout=60s

check "no alpha or beta API versions are served" no_unstable_apis
check "no alpha feature is switched on" equals 0 alpha_gates_on

finish
