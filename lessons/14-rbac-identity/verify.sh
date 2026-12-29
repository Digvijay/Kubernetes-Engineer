#!/usr/bin/env bash
# Runs the whole lesson in its own namespaces and checks the claims the chapter makes.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-14

clean_up() {
  kubectl delete namespace verify-14 verify-14-tools --ignore-not-found --wait=false >/dev/null
  kubectl delete clusterrolebinding verify-14-cleaner --ignore-not-found >/dev/null
  kubectl delete clusterrole verify-14-support verify-14-support-logs verify-14-support-rollouts --ignore-not-found >/dev/null
  kubectl delete csr verify-14-ana --ignore-not-found >/dev/null
}
trap clean_up EXIT
kubectl delete csr verify-14-ana --ignore-not-found >/dev/null
kubectl delete namespace verify-14-tools --ignore-not-found --wait >/dev/null

mine() { sed 's/lesson-14/verify-14/g' "manifests/$1"; }
account() { echo "system:serviceaccount:verify-14:$1"; }
refused() { ! "$@"; }
eventually() { # eventually SECONDS command...: retries until the command succeeds
  local end=$((SECONDS + $1)); shift
  until "$@"; do ((SECONDS < end)) || return 1; sleep 1; done
}
done_with() { k wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$1" --timeout=90s >/dev/null; }
api=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
authority=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d)
code() { # code TOKEN: the status the API server gives to a request with this token
  curl -s -o /dev/null -w '%{http_code}' --cacert <(echo "$authority") -H "Authorization: Bearer $1" \
    "$api/api/v1/namespaces/verify-14/configmaps/timetable"
}

key=$(openssl genrsa 2048 2>/dev/null)
kubectl apply -f - >/dev/null <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: verify-14-ana
spec:
  request: $(openssl req -new -key <(echo "$key") -subj /CN=ana/O=harbour-staff | base64 -w0)
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 600
  usages: [client auth]
EOF
kubectl certificate approve verify-14-ana >/dev/null
issued() { kubectl get csr verify-14-ana -o jsonpath='{.status.certificate}' | grep -q .; }
eventually 20 issued
ana_is_known() {
  curl -s --cacert <(echo "$authority") --key <(echo "$key") \
    --cert <(kubectl get csr verify-14-ana -o jsonpath='{.status.certificate}' | base64 -d) \
    -H 'Content-Type: application/json' -d '{"apiVersion":"authentication.k8s.io/v1","kind":"SelfSubjectReview"}' \
    "$api/apis/authentication.k8s.io/v1/selfsubjectreviews" | grep -q harbour-staff
}
check "a signed certificate is enough to be known as ana" ana_is_known
check "but being known allows nothing" refused k get pods --as ana

mine apps.yaml | k apply -f - >/dev/null
k create secret generic payment-key --from-literal=key=not-a-real-key >/dev/null
check "the workloads start" k wait --for=condition=Ready pod --all --timeout=90s
check "timetable reads its own ConfigMap" k exec timetable -- kubectl get configmap timetable
check "and cannot list the others" refused k exec timetable -- kubectl get configmaps
check "or read a Secret" refused k exec timetable -- kubectl get secret payment-key
check "booking carries no token at all" equals "" k get pod -l app=booking -o jsonpath='{.items[0].spec.volumes}'

check "a token for less than ten minutes is refused" refused k create token timetable --duration=5m
bound=$(k create token timetable --bound-object-kind Pod --bound-object-name timetable)
check "a token bound to a Pod works while the Pod exists" equals 200 code "$bound"
k delete pod timetable --wait >/dev/null
check "and stops working after the Pod is gone" eventually 30 equals 401 code "$bound"
check "a token for another audience is refused by the API server" \
  equals 401 code "$(k create token timetable --audience payments.ferry.example)"

mine ci.yaml | k apply -f - >/dev/null
mine cleaner-risky.yaml | kubectl apply -f - >/dev/null
check "ci cannot read Secrets" refused k get secrets --as "$(account ci)"
k create --as "$(account ci)" -f manifests/peek.yaml >/dev/null
done_with peek
check "yet a Pod it creates prints one" equals not-a-real-key k logs peek --as "$(account ci)"
k create --as "$(account ci)" -f manifests/escalate-pod.yaml >/dev/null
done_with borrowed-badge
lists_everything() { k logs borrowed-badge --as "$(account ci)" | grep -q '^kube-system'; }
check "and one that borrows an admin account lists every Secret in the cluster" lists_everything

k delete pod borrowed-badge --wait >/dev/null
mine cleaner-risky.yaml | kubectl delete -f - >/dev/null
mine cleaner-safe.yaml | kubectl apply -f - >/dev/null
tools=system:serviceaccount:verify-14-tools:cleaner
check "after the fix the account cannot be borrowed" refused k create --as "$(account ci)" -f manifests/escalate-pod.yaml
check "and it can only do its job" k auth can-i delete jobs --as "$tools"
check "not read Secrets" refused k auth can-i list secrets --as "$tools"

k create role role-maker --verb=create --resource=roles.rbac.authorization.k8s.io,rolebindings.rbac.authorization.k8s.io >/dev/null
k create rolebinding ana-makes-roles --role=role-maker --user=ana >/dev/null
check "ana cannot hand out rights she does not have" refused k create rolebinding grab --clusterrole=cluster-admin --user=ana --as ana
k create role binder --verb=bind --resource=clusterroles.rbac.authorization.k8s.io >/dev/null
k create rolebinding ana-binds --role=binder --user=ana >/dev/null
check "with the bind verb she can" k create rolebinding grab --clusterrole=cluster-admin --user=ana --as ana
check "and owns the namespace" k get secret payment-key --as ana

k create role lister --verb=list --resource=secrets >/dev/null
k create rolebinding ben-lists --role=lister --user=ben >/dev/null
check "ben may not get the Secret" refused k get secret payment-key --as ben
check "but listing shows him its contents" equals not-a-real-key \
  bash -c "kubectl --namespace verify-14 get secrets --as ben -o jsonpath='{.items[?(@.metadata.name==\"payment-key\")].data.key}' | base64 -d"

k create rolebinding eddy-edits --clusterrole=edit --user=eddy >/dev/null
check "the edit role does not include ephemeral containers" refused k auth can-i patch pods --subresource=ephemeralcontainers --as eddy
sed 's/name: peek/name: keeper/; s/"echo $KEY"/"sleep 600"/' manifests/peek.yaml | k apply -f - >/dev/null
k wait --for=condition=Ready pod/keeper --timeout=60s >/dev/null
k create role debugger --verb=get,patch --resource=pods,pods/ephemeralcontainers >/dev/null
k create rolebinding helen-debugs --role=debugger --user=helen >/dev/null
k debug keeper --as helen --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --target=app --profile=general -c look \
  -- sh -c 'tr "\0" "\n" < /proc/1/environ' >/dev/null 2>&1
stolen() { k logs keeper -c look | grep -q '^KEY=not-a-real-key'; }
check "with them, a user who cannot read Secrets reads one from a running Pod" eventually 30 stolen
mine support.yaml | kubectl apply -f - >/dev/null
collected() { equals "pods pods/log deployments replicasets" kubectl get clusterrole verify-14-support -o jsonpath='{.rules[*].resources[*]}'; }
check "an aggregated role collects the rules of the others" eventually 20 collected

k apply -f manifests/broken.yaml >/dev/null
check "the exercise is broken as intended" refused k get deployments --as "$(account reporter)"
sed 's/apiGroups: \[""\]/apiGroups: ["apps"]/' manifests/broken.yaml | k apply -f - >/dev/null
check "and naming the right API group fixes it" k get deployments --as "$(account reporter)"

finish
