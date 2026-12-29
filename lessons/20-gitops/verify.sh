#!/usr/bin/env bash
# Installs Argo CD and a Git server, runs the whole lesson in its own namespaces, checks the claims the chapter makes,
# and removes everything again.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
if kubectl get namespace lesson-20-test >/dev/null 2>&1; then
  echo "You are in the middle of the lesson. Clean up first (end of the chapter), because this script removes Argo CD."
  exit 1
fi

argo=https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/core-install.yaml
port=19418
work=$PWD/.verify-work
test=verify-20-test
forward=
clean() {
  [[ -z "$forward" ]] || kill "$forward" 2>/dev/null
  kubectl --namespace argocd delete applications.argoproj.io --all --wait >/dev/null 2>&1
  kubectl delete namespace verify-20 "$test" ferry-git argocd --ignore-not-found --wait >/dev/null
  kubectl delete customresourcedefinition applications.argoproj.io applicationsets.argoproj.io appprojects.argoproj.io --ignore-not-found >/dev/null
  kubectl delete clusterrole,clusterrolebinding argocd-application-controller --ignore-not-found >/dev/null
  rm -rf "$work"
}
clean
begin verify-20
trap clean EXIT

until_true() { local end=$((SECONDS + $1)); shift; until "$@" >/dev/null 2>&1; do [[ $SECONDS -lt $end ]] || return 1; sleep 1; done; }
a() { kubectl --namespace argocd "$@"; }
status() { a get application "$1" -o jsonpath='{.status.sync.status}/{.status.health.status}'; }
is() { equals "$2" status "$1"; }
condition() { [[ "$(a get application "$1" -o jsonpath='{.status.conditions[*].message}')" == *"$2"* ]]; }
field() { kubectl --namespace "$1" get deployment booking -o jsonpath="{$2}"; }
image='.spec.template.spec.containers[0].image'
gone() { ! kubectl "$@"; }
refresh() { a annotate applications.argoproj.io --all argocd.argoproj.io/refresh=normal --overwrite >/dev/null; }
publish() { git -C "$work" add --all && git -C "$work" commit --quiet --message "$1" && git -C "$work" push --quiet origin main && refresh; }
revert() { git -C "$work" revert --no-edit HEAD >/dev/null && git -C "$work" push --quiet origin main && refresh; }
overlay=$work/booking/overlays/production/kustomization.yaml

kubectl create namespace argocd >/dev/null
a apply --server-side --force-conflicts -f "$argo" >/dev/null
kubectl apply -f manifests/git-server.yaml >/dev/null
kubectl create namespace "$test" >/dev/null
for name in deployment/argocd-redis deployment/argocd-repo-server statefulset/argocd-application-controller; do
  check "$name starts" a rollout status "$name" --timeout=300s
done
check "the Git server starts" kubectl --namespace ferry-git rollout status deployment/git --timeout=120s

cp -r manifests/repo "$work"
sed -i 's/lesson-20-production/verify-20/; s/lesson-20-test/verify-20-test/' "$work"/applications/*.yaml
git -C "$work" init --quiet --initial-branch=main
git -C "$work" config user.name Verify
git -C "$work" config user.email verify@ferry.example
git -C "$work" remote add origin "git://localhost:$port/ferry.git"
kubectl --namespace ferry-git port-forward service/git "$port:9418" >/dev/null 2>&1 &
forward=$!
until_true 20 bash -c "</dev/tcp/localhost/$port"
git -C "$work" add --all
git -C "$work" commit --quiet --message "Describe the booking service"
check "pushing the first commit" git -C "$work" push --quiet origin main

sed 's/lesson-20-production/verify-20/; s/lesson-20-test/verify-20-test/' manifests/bootstrap.yaml | kubectl apply -f - >/dev/null
check "one root application brings up production" until_true 90 is booking-production Synced/Healthy
check "and test" until_true 60 is booking-test Synced/Healthy
check "production runs v1 three times" equals "ferry/booking:v1 3" field "$NS" "$image} {.spec.replicas"

kubectl --namespace "$test" scale deployment/booking --replicas=2 >/dev/null
check "without self-heal, drift is reported" until_true 30 is booking-test OutOfSync/Healthy
check "and left alone" equals 2 field "$test" .spec.replicas
k scale deployment/booking --replicas=1 >/dev/null
check "with self-heal, drift is corrected" until_true 30 equals 3 field "$NS" .spec.replicas
k delete service booking >/dev/null
check "a deleted Service comes back" until_true 30 k get service booking
k set env deployment/booking DEBUG=true >/dev/null
sleep 12
check "an added variable is not seen as drift" equals "DEBUG" field "$NS" '.spec.template.spec.containers[0].env[0].name'
check "and the status still says Synced" equals Synced a get application booking-production -o jsonpath='{.status.sync.status}'

sed -i 's/newTag: v1/newTag: v2/' "$overlay"
publish "Promote v2 to production"
check "a commit promotes v2" until_true 60 equals ferry/booking:v2 field "$NS" "$image"
until_true 60 is booking-production Synced/Healthy
sed -i 's/newTag: v2/newTag: v3/' "$overlay"
publish "Release v3"
check "a broken release is Synced, but not healthy" until_true 60 is booking-production Synced/Progressing
check "the old Pods keep serving" equals 3 field "$NS" .status.readyReplicas
k rollout undo deployment/booking >/dev/null 2>&1
check "an undo by hand is undone" until_true 30 equals ferry/booking:v3 field "$NS" "$image"
revert
check "git revert repairs it" until_true 60 is booking-production Synced/Healthy
check "with v2" equals ferry/booking:v2 field "$NS" "$image"

sed -i '/budget.yaml/d' "$overlay"
rm "$work/booking/overlays/production/budget.yaml"
publish "Drop the budget"
check "an object removed from Git is pruned" until_true 60 gone --namespace "$NS" get poddisruptionbudget booking
printf 'apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\nresources: []\n' >"$overlay"
publish "Remove everything by mistake"
check "an empty result is not pruned" until_true 60 condition booking-production "will wipe out all resources"
check "the app still runs" equals 3 field "$NS" .status.readyReplicas
revert
until_true 60 is booking-production Synced/Healthy
echo "  oops: [" >>"$overlay"
publish "Typing error"
check "a broken file gives a ComparisonError" until_true 60 condition booking-production "failed to generate manifest"
k scale deployment/booking --replicas=1 >/dev/null
sleep 10
check "and self-heal is off meanwhile" equals 1 field "$NS" .spec.replicas
revert
check "the revert brings both back" until_true 60 equals 3 field "$NS" .spec.replicas

kubectl --namespace "$test" scale deployment/booking --replicas=2 >/dev/null
sleep 3
refresh
check "after a new commit, a sync undoes drift even without self-heal" until_true 60 equals 1 field "$test" .spec.replicas
until_true 60 is booking-test Synced/Healthy

kubectl apply -f manifests/broken.yaml >/dev/null
check "the exercise: the project forbids the namespace" until_true 30 condition booking-spare "do not match any of the allowed destinations"
a patch application booking-spare --type=merge -p "{\"spec\":{\"destination\":{\"namespace\":\"$test\"}}}" >/dev/null
check "the exercise: the branch does not exist" until_true 30 condition booking-spare "unable to resolve 'master' to a commit SHA"

a patch application booking-spare --type=merge -p '{"spec":{"source":{"targetRevision":"main"}}}' >/dev/null
check "two applications for one object give a warning" until_true 60 condition booking-test "is part of applications"
check "and the spare overwrites the test system" until_true 60 equals ferry/booking:v1 field "$test" "$image"
a delete application booking-spare >/dev/null
sleep 5
refresh
sleep 8
check "the test system keeps the damage of the spare" equals ferry/booking:v1 field "$test" "$image"
a patch application booking-test --type=merge -p '{"operation":{"sync":{"prune":true}}}' >/dev/null
check "a sync on request repairs it" until_true 60 equals ferry/booking:v2 field "$test" "$image"

finish
