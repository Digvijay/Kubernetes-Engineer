#!/usr/bin/env bash
# Prints who can reach what, by really trying. Usage: bash reach.sh NAMESPACE [OTHER_NAMESPACE]
# Every caller is a Pod with a shell; every target is a Service name.
set -uo pipefail
ns=${1:?usage: reach.sh NAMESPACE [OTHER_NAMESPACE]}
other=${2:-}

try() { # try NAMESPACE POD TARGET
  if kubectl -n "$1" exec "$2" -- timeout 3 wget -qO- -T 2 "http://$3.$ns/" >/dev/null 2>&1; then echo yes; else echo -; fi
}

printf '%-36s %-8s %s\n' FROM booking payments
for pod in website stranger; do
  printf '%-36s %-8s %s\n' "$pod" "$(try "$ns" "$pod" booking)" "$(try "$ns" "$pod" payments)"
done
if [[ -n "$other" ]]; then
  for pod in monitoring intern-laptop; do
    printf '%-36s %-8s %s\n' "$other/$pod" "$(try "$other" "$pod" booking)" "$(try "$other" "$pod" payments)"
  done
fi
