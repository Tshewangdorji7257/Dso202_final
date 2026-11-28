#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
context=${HOSTEL_KUBE_CONTEXT:-k3d-hostel}
base=${HOSTEL_BASE_URL:-http://127.0.0.1:8080}
k() { kubectl --context "$context" --request-timeout=5s -n hostel "$@"; }
metric='/apis/custom.metrics.k8s.io/v1beta1/namespaces/hostel/pods/*/http_requests_per_second'
MSYS2_ARG_CONV_EXCL=/apis/ k get --raw "$metric" | jq -e '.items | length > 0' >/dev/null
k get deployment complaint -o json | jq -e '.spec.replicas == 2 and .status.readyReplicas == 2' >/dev/null || {
  echo 'Wait until complaint has settled at two ready replicas before starting the test.' >&2
  exit 1
}

start=$SECONDS
k6 run -e "BASE_URL=$base" "$root/k6/load.js" &
load_pid=$!
trap 'kill "$load_pid" 2>/dev/null || true' EXIT
scaled=0
while (( SECONDS - start < 120 )); do
  if counts=$(k get deployment complaint -o json); then
    desired=$(jq -br '.spec.replicas // 0' <<< "$counts")
    ready=$(jq -br '.status.readyReplicas // 0' <<< "$counts")
    printf '%3ss complaint desired=%s ready=%s\n' "$((SECONDS - start))" "$desired" "$ready"
    if (( desired == 8 && ready == 8 && SECONDS - start <= 120 )); then
      scaled=1
      break
    fi
  fi
  sleep 3
done
load_status=0
wait "$load_pid" || load_status=$?
trap - EXIT
if (( scaled == 0 )); then
  echo 'Complaint did not reach eight ready replicas within 120 seconds.' >&2
  k describe hpa complaint >&2
fi
(( scaled == 1 && load_status == 0 ))
