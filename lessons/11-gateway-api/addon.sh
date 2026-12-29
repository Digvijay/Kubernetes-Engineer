#!/usr/bin/env bash
# Installs or removes what this lesson adds to the cluster: the Gateway API resource types and
# Envoy Gateway, both pinned and from their own releases. Usage: bash addon.sh install | remove
set -euo pipefail
gateway_api=v1.7.1
envoy_gateway=v1.10.1
types="https://github.com/kubernetes-sigs/gateway-api/releases/download/$gateway_api/standard-install.yaml"
envoy_types="https://github.com/envoyproxy/gateway/releases/download/$envoy_gateway/envoy-gateway-crds.yaml"

case "${1:-}" in
  install)
    kubectl apply --server-side -f "$types"
    kubectl apply --server-side -f "$envoy_types"
    helm upgrade --install envoy-gateway oci://docker.io/envoyproxy/gateway-helm \
      --version "$envoy_gateway" --namespace envoy-gateway-system --create-namespace \
      --set crds.enabled=false --wait --timeout 5m
    ;;
  remove)
    # Gateways go first, so that the controller can still clean up the proxies it started.
    kubectl delete gateways.gateway.networking.k8s.io --all --all-namespaces --wait
    helm uninstall envoy-gateway --namespace envoy-gateway-system --wait
    kubectl delete namespace envoy-gateway-system --wait
    # Helm leaves these behind, because they belong to steps that run before the installation.
    kubectl delete clusterrole,clusterrolebinding --ignore-not-found "envoy-gateway-gateway-helm-certgen:envoy-gateway-system"
    kubectl delete mutatingwebhookconfiguration --ignore-not-found envoy-gateway-topology-injector.envoy-gateway-system
    kubectl delete --ignore-not-found -f "$envoy_types"
    kubectl delete --ignore-not-found -f "$types"
    ;;
  *)
    echo "usage: bash addon.sh install | remove" >&2
    exit 2
    ;;
esac
