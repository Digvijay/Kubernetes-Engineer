# Shared helpers for every lesson's verify.sh. Source it, do not run it.
set -uo pipefail

passed=0
failed=0

# begin NAMESPACE: start from an empty namespace and use it for every "k" call.
begin() {
  NS=$1
  kubectl delete namespace "$NS" --ignore-not-found --wait >/dev/null
  kubectl create namespace "$NS" >/dev/null
  trap 'kubectl delete namespace "$NS" --ignore-not-found --wait=false >/dev/null' EXIT
}

k() { kubectl --namespace "$NS" "$@"; }

# check "what should be true" command [args...]: passes when the command succeeds.
check() {
  local what=$1 output
  shift
  if output=$("$@" 2>&1); then
    echo "PASS  $what"
    passed=$((passed + 1))
  else
    echo "FAIL  $what"
    echo "$output" | tail -5 | sed 's/^/      /'
    failed=$((failed + 1))
  fi
}

# equals EXPECTED command [args...]: succeeds when the command prints exactly EXPECTED.
equals() {
  local expected=$1 actual
  shift
  actual=$("$@")
  [[ "$actual" == "$expected" ]] || { echo "expected '$expected', got '$actual'"; return 1; }
}

# says TEXT command [args...]: succeeds when the output contains TEXT, whatever the exit code.
# Safer than "command | grep -q", which pipefail can turn into a false failure.
says() {
  local text=$1 output
  shift
  output=$("$@" 2>&1)
  [[ "$output" == *"$text"* ]] || { echo "$output"; return 1; }
}

finish() {
  echo
  echo "$passed passed, $failed failed."
  [[ $failed -eq 0 ]]
}
