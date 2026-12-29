#!/usr/bin/env bash
# Runs the lesson in its own namespaces and checks the claims the chapter makes about the cluster.
# The image scan and the provenance check are not repeated here: they need large downloads.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-15

clean_up() {
  kubectl delete namespace verify-15 verify-15-strict --ignore-not-found --wait=false >/dev/null
  kubectl delete validatingadmissionpolicybinding verify-15-registries --ignore-not-found >/dev/null
  kubectl delete validatingadmissionpolicy verify-15-registries --ignore-not-found >/dev/null
}
trap clean_up EXIT
kubectl delete namespace verify-15-strict --ignore-not-found --wait >/dev/null
kubectl create namespace verify-15-strict >/dev/null
kubectl label namespace verify-15-strict pod-security.kubernetes.io/enforce=restricted >/dev/null

s() { kubectl --namespace verify-15-strict "$@"; }
refused() { ! "$@"; }
says() { # says TEXT command...: the command's output contains TEXT, whether or not it succeeds
  local text=$1 output; shift
  output=$("$@" 2>&1)
  echo "$output"
  grep -qF -- "$text" <<<"$output"
}
eventually() { # eventually SECONDS command...: retries until the command succeeds
  local end=$((SECONDS + $1)); shift
  until "$@"; do ((SECONDS < end)) || return 1; sleep 1; done
}
inside() { k exec "$1" -- sh -c "$2"; }
field() { inside "$1" "awk '/^$2:/ {print \$2}' /proc/self/status"; }

k apply -f manifests/root.yaml -f manifests/locked.yaml >/dev/null
check "both Pods start" k wait --for=condition=Ready pod --all --timeout=90s
check "by default a container may run as root" equals 0 inside root 'id -u'
check "with 14 capabilities" equals 00000000a80425fb field root CapEff
check "and no system call filter" equals 0 field root Seccomp
check "the locked one runs as 10001" equals 10001 inside locked 'id -u'
check "with no capabilities" equals 0000000000000000 field locked CapEff
check "with a system call filter" equals 2 field locked Seccomp
check "and no way to gain privileges" equals 1 field locked NoNewPrivs
check "it cannot change its own files" refused inside locked 'touch /bin/tool'

waiting() { equals CreateContainerConfigError k get pod nonroot -o jsonpath='{.status.containerStatuses[0].state.waiting.reason}'; }
k run nonroot --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true}}}' -- sleep 60 >/dev/null
check "runAsNonRoot refuses an image that starts as root" eventually 30 waiting

sed 's/name: root/name: mapped/; s/^spec:/spec:\n  hostUsers: false/' manifests/root.yaml | k apply -f - >/dev/null
k wait --for=condition=Ready pod/mapped --timeout=60s >/dev/null
mapped() { [[ $(inside mapped 'id -u') == 0 && $(inside mapped "awk '{print \$2}' /proc/self/uid_map") -gt 65535 ]]; }
check "with hostUsers: false root is an ordinary user on the node" mapped

check "a restricted namespace refuses the Pod" says 'violates PodSecurity "restricted' s apply -f manifests/root.yaml
check "but accepts the Deployment" s apply -f manifests/plain.yaml
stuck() { equals FailedCreate s get deployment booking -o jsonpath='{.status.conditions[?(@.type=="ReplicaFailure")].reason}'; }
check "which then has no Pods" eventually 30 stuck
s delete deployment booking >/dev/null
s apply -f manifests/hardened.yaml >/dev/null
check "the hardened Deployment runs there" s rollout status deployment/booking --timeout=90s
writable() { sed '/readOnlyRootFilesystem/d' manifests/locked.yaml | s apply --dry-run=server -f -; }
check "restricted does not ask for a read-only filesystem" writable

kubectl label namespace verify-15 pod-security.kubernetes.io/enforce=baseline pod-security.kubernetes.io/warn=restricted >/dev/null
check "baseline refuses a privileged Pod" says 'violates PodSecurity "baseline' \
  k run hostile --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --privileged -- sleep 60
check "warn mode warns" says 'Warning: would violate PodSecurity "restricted' k apply -f manifests/plain.yaml
check "and still lets it run" k rollout status deployment/booking --timeout=60s
check "a dry run lists what a stricter level would break" says 'existing pods in namespace "verify-15" violate' \
  kubectl label --dry-run=server --overwrite namespace verify-15 pod-security.kubernetes.io/enforce=restricted

k apply -f manifests/broken.yaml >/dev/null
k expose deployment booking --port 80 --target-port 8080 >/dev/null
check "the exercise looks healthy" k rollout status deployment/booking --timeout=60s
fails_to_save() { says '500 Internal Server Error' inside locked "wget -qO- -T 5 --post-data= 'http://booking/bookings?name=Ana'"; }
check "and answers 500 when it should save a booking" eventually 20 fails_to_save
k apply -f manifests/hardened.yaml >/dev/null 2>&1
k rollout status deployment/booking --timeout=90s >/dev/null
saves() { inside locked "wget -qO- -T 5 --post-data= 'http://booking/bookings?name=Ana'" | grep -q '"booked":"Ana"'; }
check "with a writable volume it can" eventually 20 saves

sed 's/lesson-15/verify-15/g' manifests/registries.yaml | kubectl apply -f - >/dev/null
kubectl label namespace verify-15 ferry.example/trusted-images=true >/dev/null
from_elsewhere() { says 'images must come from' k run outsider --image=docker.io/library/nginx:1.29 --dry-run=server; }
check "the policy refuses an image from elsewhere" eventually 30 from_elsewhere
check "also as a debug container" says 'images must come from' k debug locked --image=docker.io/library/nginx:1.29 --profile=restricted -- true
check "and accepts the course app" k run insider --image=ferry/booking:v1 --dry-run=server
check "but also any short name under ferry/, which means Docker Hub" k run other --image=ferry/anything-from-docker-hub:latest --dry-run=server

finish
