#!/usr/bin/env bash
# Runs the whole lesson in its own namespaces and checks the claims the chapter makes.
# Installs the add-on when it is missing, and removes it again if so.
cd "$(dirname "$0")"
source ../../scripts/lib.sh
begin verify-11

installed=false
clean_up() {
  kubectl delete gateway --all --namespace verify-11-edge --ignore-not-found --wait >/dev/null 2>&1
  kubectl delete namespace verify-11 verify-11-edge verify-11-fares verify-11-other --ignore-not-found --wait >/dev/null 2>&1
  kubectl delete gatewayclass verify-11 --ignore-not-found >/dev/null 2>&1
  kubectl delete envoyproxy verify-11 --namespace envoy-gateway-system --ignore-not-found >/dev/null 2>&1
  if $installed; then bash addon.sh remove >/dev/null 2>&1; fi
}
trap clean_up EXIT

if ! helm status envoy-gateway --namespace envoy-gateway-system >/dev/null 2>&1; then
  installed=true
  check "the add-on installs" bash addon.sh install
fi

mine() { sed 's/lesson-11/verify-11/g' "manifests/$1"; }
eventually() { # eventually SECONDS command...: retries until the command succeeds
  local end=$((SECONDS + $1)); shift
  until "$@"; do ((SECONDS < end)) || return 1; sleep 1; done
}
port() {
  kubectl --namespace envoy-gateway-system get service \
    -l gateway.envoyproxy.io/owning-gateway-namespace=verify-11-edge \
    -o jsonpath="{.items[0].spec.ports[?(@.port==$1)].nodePort}"
}
visit() { curl -s -m 60 --connect-to "::$address:$http" "$@"; }
answers() { local want=$1; shift; visit "$@" | grep -q "$want"; }
status() { local want=$1; shift; [[ $(visit -o /dev/null -w '%{http_code}' "$@") == "$want" ]]; }
share() { # share PATTERN LOW HIGH command...: how many output lines match, out of 1,000
  local pattern=$1 low=$2 high=$3 n
  shift 3
  n=$("$@" | grep -c "$pattern")
  echo "$n of 1000"
  ((n >= low && n <= high))
}
bodies() { visit -w '\n' "http://booking.ferry.example/?n=[1-1000]"; }
codes() { visit -o /dev/null -w '%{http_code}\n' "http://booking.ferry.example/?n=[1-1000]"; }
reason() { # reason NAMESPACE ROUTE REASON
  kubectl --namespace "$1" get httproute "$2" -o jsonpath='{.status.parents[0].conditions[*].reason}' | grep -qw "$3"
}
listener() { # listener NAME REASON
  kubectl --namespace verify-11-edge get gateway front-door \
    -o jsonpath="{.status.listeners[?(@.name=='$1')].conditions[*].reason}" | grep -qw "$2"
}
older_types() {
  local output
  output=$(kubectl apply --server-side --dry-run=server \
    -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml 2>&1)
  echo "$output"
  grep -q 'Installing CRDs with version before' <<<"$output"
}

mine namespaces.yaml | kubectl apply -f - >/dev/null 2>&1
mine class.yaml | kubectl apply -f - >/dev/null
mine gateway.yaml | kubectl apply -f - >/dev/null
k apply -f manifests/booking.yaml >/dev/null
mine route.yaml | k apply -f - >/dev/null
check "the GatewayClass is accepted" kubectl wait --for=condition=Accepted gatewayclass/verify-11 --timeout=60s
check "the Gateway gets a proxy and an address" \
  kubectl --namespace verify-11-edge wait --for=condition=Programmed gateway/front-door --timeout=240s
check "both versions are ready" k wait --for=condition=Available deployment --all --timeout=90s
address=$(kubectl --namespace verify-11-edge get gateway front-door -o jsonpath='{.status.addresses[0].value}')
http=$(port 80)

check "an ordinary visitor gets v1" eventually 30 answers '"version":"v1"' http://booking.ferry.example/
check "the preview header gets v2" answers '"version":"v2"' -H 'x-preview: yes' http://booking.ferry.example/
check "an unknown host gets a 404" status 404 http://other.ferry.example/

mine canary.yaml | k apply -f - >/dev/null
check "a tenth of the traffic starts reaching v2" eventually 20 share '"v2"' 60 140 bodies
k scale deployment booking-v2 --replicas=0 >/dev/null
k wait --for=delete pod -l version=v2 --timeout=60s >/dev/null
check "a canary without Pods fails its share instead of moving it to v1" eventually 20 share 503 50 150 codes
k scale deployment booking-v2 --replicas=2 >/dev/null

kubectl create namespace verify-11-other >/dev/null
mine route.yaml | kubectl --namespace verify-11-other apply -f - >/dev/null
check "a namespace without the label cannot attach a route" eventually 20 reason verify-11-other booking NotAllowedByListeners

mine fares.yaml | kubectl apply -f - >/dev/null
mine fares-route.yaml | k apply -f - >/dev/null
kubectl --namespace verify-11-fares rollout status deployment/fares --timeout=60s >/dev/null
check "a Service in another namespace needs permission" eventually 20 reason verify-11 fares RefNotPermitted
check "until then visitors get a 500" eventually 20 status 500 http://booking.ferry.example/fares
mine fares-grant.yaml | kubectl apply -f - >/dev/null
check "a ReferenceGrant opens it" eventually 20 answers 'Fares start at 12' http://booking.ferry.example/fares

pem=$(openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=ferry.example \
  -addext 'subjectAltName=DNS:*.ferry.example' -keyout - -out - 2>/dev/null)
certificate=$(openssl x509 <<<"$pem")
mine gateway-tls.yaml | kubectl apply -f - >/dev/null
check "a listener without its certificate is not programmed" eventually 20 listener https InvalidCertificateRef
kubectl --namespace verify-11-edge create secret tls ferry-tls \
  --cert <(echo "$certificate") --key <(openssl pkey <<<"$pem") >/dev/null
check "with the certificate it is" eventually 30 listener https Programmed
https=$(port 443)
secure() { curl -s -m 10 --cacert <(echo "$certificate") --connect-to "::$address:$https" https://booking.ferry.example/ | grep -q booking; }
untrusted() { curl -s -m 10 --connect-to "::$address:$https" https://booking.ferry.example/; [[ $? -eq 60 ]]; }
check "HTTPS works for a client that trusts the certificate" eventually 30 secure
check "and is refused by one that does not" untrusted

mine broken.yaml | k apply -f - >/dev/null
check "the exercise is broken as intended" eventually 20 reason verify-11 tickets NoMatchingListenerHostname
check "older Gateway API types are refused over newer ones" older_types

finish
