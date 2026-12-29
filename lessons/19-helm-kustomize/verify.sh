#!/usr/bin/env bash
# Runs the whole lesson in its own namespaces and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-19

production=verify-19-production
work=.verify-work
trap 'rm -rf "$work"; kubectl delete namespace "$NS" "$production" --ignore-not-found --wait=false >/dev/null' EXIT
kubectl delete namespace "$production" --ignore-not-found --wait >/dev/null
kubectl create namespace "$production" >/dev/null
rm -rf "$work"
cp -r manifests/kustomize "$work"

visit() { kubectl get --raw "/api/v1/namespaces/$1/services/$2:80/proxy/"; }
shows() { [[ "$(visit "$1" "$2")" == *"$3"* ]] || { visit "$1" "$2"; return 1; }; }
until_true() { local end=$((SECONDS + $1)); shift; until "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || return 1; sleep 1; done; }
contains() { local text=$1 output; shift; output=$("$@" 2>&1); [[ "$output" == *"$text"* ]] || { echo "$output"; return 1; }; }
fails() { ! "$@"; }
rollout() { k rollout status "deployment/$1" --timeout=120s; }
greet() { sed -i "s/GREETING=.*/GREETING=$1/" "$work/overlays/test/kustomization.yaml"; k apply -k "$work/overlays/test" >/dev/null; rollout booking >/dev/null; }
h() { helm --namespace "$NS" "$@"; }
replicas() { k get deployment "$1" -o jsonpath='{.spec.replicas}'; }

# Kustomize
k apply -k "$work/overlays/test" >/dev/null
kubectl --namespace "$production" apply -k "$work/overlays/production" >/dev/null
check "the test overlay starts" rollout booking
check "the production overlay starts" kubectl --namespace "$production" rollout status deployment/booking --timeout=120s
check "test runs v2 with its own greeting" bash -c "$(declare -f visit shows); shows $NS booking 'TEST SYSTEM' && shows $NS booking '\"version\":\"v2\"'"
check "production runs three copies of v1" equals "3 ferry/booking:v1" kubectl --namespace "$production" get deployment booking \
  -o jsonpath='{.spec.replicas} {.spec.template.spec.containers[0].image}'
greet one
check "a new greeting replaces the Pods" until_true 30 shows "$NS" booking '"greeting":"one"'
check "and the old ConfigMap is still there" equals 2 bash -c "kubectl -n $NS get configmap -o name | grep -c booking-settings"
printf 'generatorOptions:\n  disableNameSuffixHash: true\n' >>"$work/base/kustomization.yaml"
greet two
greet three
check "without the hash the ConfigMap changes" equals three k get configmap booking-settings -o jsonpath='{.data.GREETING}'
check "but the Pods keep the old greeting" until_true 20 shows "$NS" booking '"greeting":"two"'
k delete -k "$work/overlays/test" >/dev/null
sed -i '/generatorOptions/,$d' "$work/base/kustomization.yaml"

check "the exercise renders without an error" kubectl kustomize "$work/overlays/broken"
check "but it still uses v1" bash -c "kubectl kustomize $work/overlays/broken | grep -q 'image: ferry/booking:v1'"
check "and nothing refers to the new ConfigMap" equals 1 bash -c "kubectl kustomize $work/overlays/broken | grep -c 'name: booking-setting-'"
sed -i 's/- name: booking$/- name: ferry\/booking/; s/- name: booking-setting$/- name: booking-settings\n    behavior: merge/' "$work/overlays/broken/kustomization.yaml"
fixed() { local out; out=$(kubectl kustomize "$work/overlays/broken"); [[ "$out" == *"ferry/booking:v2"* && "$out" == *"Winter timetable"* && "$out" != *"Welcome aboard"* ]]; }
check "the described fix gives v2 and the winter greeting" fixed

# Helm
check "the chart has no lint errors" helm lint manifests/chart
check "install" h install booking manifests/chart --wait --timeout 120s
check "a second release fits next to the first" h install harbour manifests/chart --set replicas=1 --wait --timeout 120s
h upgrade booking manifests/chart --set greeting=Hello --wait >/dev/null
check "a changed value replaces the Pods" until_true 30 shows "$NS" booking '"greeting":"Hello"'
h upgrade booking manifests/chart --set replicas=3 --wait >/dev/null
check "the next --set forgets the earlier one" until_true 30 shows "$NS" booking '"greeting":"Welcome aboard"'

k scale deployment/booking --replicas=5 >/dev/null
check "Helm 4 refuses to overwrite a manual scale" contains 'conflict with "kubectl"' h upgrade booking manifests/chart --set replicas=3
check "--force-conflicts takes the field back" h upgrade booking manifests/chart --set replicas=3 --force-conflicts
check "and the count is 3 again" equals 3 replicas booking

check "a broken image is reported as deployed" contains "STATUS: deployed" h upgrade booking manifests/chart --set replicas=3 --set image.tag=v9
check "after that, --rollback-on-failure falls back to the broken release" says "error occurred while rolling back" \
  h upgrade booking manifests/chart --set replicas=3 --set image.tag=v8 --rollback-on-failure --timeout 8s
check "and v9 is still asked for" says "ferry/booking:v9" k get deployment booking -o jsonpath='{.spec.template.spec.containers[0].image}'
check "a good upgrade restores a release to go back to" h upgrade booking manifests/chart --set replicas=3 --wait --timeout 60s
check "--rollback-on-failure notices it" fails h upgrade booking manifests/chart --set replicas=3 --set image.tag=v9 --rollback-on-failure --timeout 15s
check "and goes back to the working version" contains "ferry/booking:v1" k get deployment booking -o jsonpath='{.spec.template.spec.containers[0].image}'

printf 'image:\n  tag: 1.10\n' >"$work/number.yaml"
check "the schema rejects a tag without quotes" contains "got number, want string" helm template booking manifests/chart -f "$work/number.yaml"
check "without the schema 1.10 becomes 1.1" contains 'ferry/booking:1.1"' helm template booking manifests/chart -f "$work/number.yaml" --skip-schema-validation
check "the schema rejects a misspelt setting" contains "'replica' not allowed" helm template booking manifests/chart --set replica=5
check "uninstall" h uninstall booking harbour

finish
