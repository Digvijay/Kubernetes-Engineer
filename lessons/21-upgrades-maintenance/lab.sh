#!/usr/bin/env bash
# A separate cluster to practise on, so your course cluster is never at risk.
#
#   lab.sh up                    create a 1.37 cluster with the booking app and a client that never stops asking
#   lab.sh install NODE TOOL...  put the new version of kubeadm, kubelet or kubectl on a node
#   lab.sh control-plane         upgrade the control plane
#   lab.sh worker NODE           upgrade one worker: kubeadm, drain, kubelet, uncordon
#   lab.sh client                stop the client and print how many of its requests failed
#   lab.sh snapshot              save an etcd snapshot to /root/snapshot.db on the control plane node
#   lab.sh restore               put the cluster back to that snapshot
#   lab.sh down                  delete the cluster
set -euo pipefail
cd "$(dirname "$0")"
source ../../cluster/versions.env

old=v1.37.0
new=$KUBERNETES_VERSION
lab="$CLUSTER_NAME-upgrade"
control="$lab-control-plane"
tools="$HOME/.cache/ferry-$new"
export KUBECONFIG="$HOME/.kube/$lab"

download() {
  local tool=$1 url
  url="https://dl.k8s.io/release/$new/bin/linux/$(dpkg --print-architecture)/$tool"
  mkdir -p "$tools"
  [[ -f "$tools/$tool" ]] || curl -fsSL --retry 3 -o "$tools/$tool" "$url"
  if ! echo "$(curl -fsSL --retry 3 "$url.sha256")  $tools/$tool" | sha256sum --check --quiet; then
    rm -f "$tools/$tool"
    return 1
  fi
}

install_tools() {
  local node=$1 tool
  shift
  for tool in "$@"; do
    download "$tool"
    docker cp --quiet "$tools/$tool" "$node:/usr/bin/$tool.new"
    docker exec "$node" sh -c "install -m 0755 /usr/bin/$tool.new /usr/bin/$tool && rm /usr/bin/$tool.new"
  done
}

# A new kubelet restarts every container on its node, the API server included. One good answer is
# not enough: wait until the API server has answered ten times in a row.
wait_for_api() {
  local good=0
  until ((good >= 10)); do
    if kubectl get --raw /readyz --request-timeout=2s >/dev/null 2>&1; then good=$((good + 1)); else good=0; fi
    sleep 1
  done
}

restart_kubelet() {
  docker exec "$1" sh -c 'systemctl daemon-reload && systemctl restart kubelet'
  wait_for_api
  until [[ "$(kubectl get node "$1" -o jsonpath='{.status.nodeInfo.kubeletVersion}')" == "$new" ]]; do sleep 1; done
  kubectl wait --for=condition=Ready "node/$1" --timeout=180s
  kubectl uncordon "$1"
}

etcd() { kubectl -n kube-system exec "etcd-$control" -- "$@"; }

up() {
  kind create cluster --name "$lab" --image "kindest/node:$old" --config ../../cluster/kind.yaml --wait 180s
  kubectl wait --for=condition=Ready nodes --all --timeout=180s
  kind load docker-image --name "$lab" ferry/booking:v1
  kubectl apply -f manifests/booking.yaml
  kubectl rollout status deployment/booking --timeout=180s
  kubectl apply -f manifests/client.yaml
  kubectl wait --for=condition=Ready pod/client --timeout=180s
  kubectl get nodes
  echo "Use it with: export KUBECONFIG=$KUBECONFIG"
}

# kind's nodes share the kernel of your machine, which may not offer its configuration for kubeadm to check.
kernel_check=--ignore-preflight-errors=SystemVerification

control_plane() {
  install_tools "$control" kubeadm
  docker exec "$control" kubeadm config images pull --kubernetes-version "$new"
  docker exec "$control" kubeadm upgrade apply "$new" --yes "$kernel_check"
  kubectl drain "$control" --ignore-daemonsets --pod-selector='app!=client' --timeout=180s
  install_tools "$control" kubelet kubectl
  restart_kubelet "$control"
}

worker() {
  local node=$1
  install_tools "$node" kubeadm
  docker exec "$node" kubeadm upgrade node "$kernel_check"
  kubectl drain "$node" --ignore-daemonsets --timeout=300s
  install_tools "$node" kubelet kubectl
  restart_kubelet "$node"
}

client() {
  {
    kubectl logs --follow client &
    kubectl delete pod client --wait >/dev/null
    wait
  } | sort | uniq -c
}

snapshot() {
  local pki=/etc/kubernetes/pki/etcd
  etcd etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$pki/ca.crt --cert=$pki/server.crt --key=$pki/server.key \
    snapshot save /var/lib/etcd/snapshot.db
  docker exec "$control" sh -c 'mv /var/lib/etcd/snapshot.db /root/snapshot.db
    cp "/proc/$(pidof etcd)/root/usr/local/bin/etcdutl" /usr/local/bin/etcdutl'
  docker exec "$control" etcdutl snapshot status /root/snapshot.db --write-out table
}

restore() {
  # 1. Stop the control plane. 2. Restore into an empty directory. 3. Start it again.
  docker exec "$control" sh -euc '
    mkdir -p /etc/kubernetes/stopped
    mv /etc/kubernetes/manifests/*.yaml /etc/kubernetes/stopped/
    while [ -n "$(crictl ps --quiet --name "etcd|kube-")" ]; do
      [ "$(crictl ps --name "etcd|kube-" | grep -v kube-proxy | wc -l)" -le 1 ] && break
      sleep 1
    done
    rm -rf /var/lib/etcd-before-restore
    mv /var/lib/etcd /var/lib/etcd-before-restore
    flag() { sed -n "s/^ *- --$1=//p" /etc/kubernetes/stopped/etcd.yaml; }
    etcdutl snapshot restore /root/snapshot.db --data-dir /var/lib/etcd \
      --name "$(flag name)" --initial-cluster "$(flag initial-cluster)" \
      --initial-advertise-peer-urls "$(flag initial-advertise-peer-urls)" \
      --bump-revision 1000000000 --mark-compacted
    mv /etc/kubernetes/stopped/*.yaml /etc/kubernetes/manifests/'
  wait_for_api
  echo "The API server answers again."
}

case "${1:-}" in
  up) up ;;
  install) shift; install_tools "$@" ;;
  control-plane) control_plane ;;
  worker) worker "${2:?which node?}" ;;
  client) client ;;
  snapshot) snapshot ;;
  restore) restore ;;
  down) kind delete cluster --name "$lab" ;;
  *) sed -n '2,12p' "$0"; exit 1 ;;
esac
