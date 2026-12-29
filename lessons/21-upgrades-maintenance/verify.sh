#!/usr/bin/env bash
# Upgrades a separate practice cluster from 1.37 to the course version, then breaks and restores it.
# Your course cluster is not touched. Takes 5 to 10 minutes and about 2 GB of memory.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
source ../../cluster/versions.env

lab="$CLUSTER_NAME-upgrade"
control="$lab-control-plane"
export KUBECONFIG="$HOME/.kube/$lab"
trap 'bash lab.sh down >/dev/null 2>&1; rm -f "$KUBECONFIG"' EXIT

lab() { local output; output=$(bash lab.sh "$@" 2>&1) || { tail -5 <<<"$output"; return 1; }; }
fails() { ! "$@"; }
kubelets() { kubectl get nodes -o jsonpath='{range .items[*]}{.status.nodeInfo.kubeletVersion}{"\n"}{end}' | sort | uniq -c | awk '{printf "%s%s x%s", s, $2, $1; s=", "}'; }
server() { kubectl version -o json | jq -r .serverVersion.gitVersion; }
issued() { docker exec "$control" openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -startdate; }
serving() { equals 4 kubectl -n default get deployment booking -o jsonpath='{.status.readyReplicas}'; }
# Asks the nodes, not the API: after a restore the API first repeats the status from the snapshot.
containers() { for node in "$lab-worker" "$lab-worker2"; do docker exec "$node" crictl ps --quiet --name '^booking$'; done | wc -l; }
within() { local end=$((SECONDS + $1)); shift; until "$@" >/dev/null 2>&1; do ((SECONDS < end)) || { "$@"; return 1; }; sleep 2; done; }
answers() {
  kubectl -n default run asker --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --restart=Never --command -- \
    sh -c 'for i in $(seq 60); do wget -qO- -T 2 http://booking/ && exit 0; sleep 1; done; exit 1' >/dev/null &&
    kubectl -n default wait --for=jsonpath='{.status.phase}'=Succeeded pod/asker --timeout=120s
}
drain() { kubectl drain "$1" --ignore-daemonsets --pod-selector=app=lighthouse --timeout="$2"; }

lab down
check "a practice cluster with 1.37 starts" lab up
begin verify-21
trap 'bash lab.sh down >/dev/null 2>&1; rm -f "$KUBECONFIG"' EXIT
kubectl -n kube-system create poddisruptionbudget coredns --selector=k8s-app=kube-dns --max-unavailable=1 >/dev/null
check "all kubelets are on 1.37" equals "v1.37.0 x3" kubelets

# The exercise: a budget that never allows anything
k apply -f manifests/broken.yaml >/dev/null
k rollout status deployment/lighthouse --timeout=120s >/dev/null
node=$(k get pod -l app=lighthouse -o jsonpath='{.items[0].spec.nodeName}')
check "one copy and minAvailable 1 block a drain" fails drain "$node" 10s
k scale deployment lighthouse --replicas=2 >/dev/null
k rollout status deployment/lighthouse --timeout=120s >/dev/null
check "a second copy unblocks it" drain "$node" 90s
kubectl uncordon "$node" >/dev/null
kubectl delete namespace "$NS" --wait >/dev/null

# Control plane first, then the workers
before=$(issued)
check "the control plane is upgraded" lab control-plane
check "the API server has the new version" equals "$KUBERNETES_VERSION" server
check "workers may stay behind" equals "v1.37.0 x2, $KUBERNETES_VERSION x1" kubelets
check "the upgrade renewed the certificates" fails equals "$before" issued
check "the app kept its four Pods" serving
check "the first worker is upgraded" lab worker "$lab-worker"
check "the second worker is upgraded" lab worker "$lab-worker2"
check "all nodes have the new version" equals "$KUBERNETES_VERSION x3" kubelets

few_failures() {
  local ok failed
  read -r ok failed <<<"$(sed -n 's/.*ok=\([0-9]*\) failed=\([0-9]*\)/\1 \2/p' <<<"$result")"
  echo "ok=$ok failed=$failed"
  ((ok > 100 && failed * 100 < ok))
}
result=$(bash lab.sh client 2>&1)
check "the client lost less than 1% of its requests" few_failures
echo "      $(grep -o 'ok=.*' <<<"$result")"

# Backup and restore
kubectl -n default create configmap before --from-literal=note=kept >/dev/null
kubectl -n default create secret generic till --from-literal=pin=not-a-real-pin-4417 >/dev/null
check "an etcd snapshot is saved" lab snapshot
check "the snapshot contains the Secret in plain text" docker exec "$control" grep -qa not-a-real-pin-4417 /root/snapshot.db
kubectl -n default create configmap after --from-literal=note=lost >/dev/null
kubectl -n default delete deployment booking --wait >/dev/null
check "the deleted app has stopped" within 90 equals 0 containers
check "the snapshot is restored" lab restore
check "what existed then is back" kubectl -n default get configmap before
check "what came later is gone" fails kubectl -n default get configmap after
check "the deleted app really runs again" within 180 equals 4 containers
check "and answers" answers

finish
