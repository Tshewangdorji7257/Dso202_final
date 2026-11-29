#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
context=${HOSTEL_KUBE_CONTEXT:-k3d-hostel}
base=${HOSTEL_BASE_URL:-http://127.0.0.1:8080}
mode=${1:-}
node=${2:-}
k() { kubectl --context "$context" "$@"; }

if [[ $mode != pod && $mode != drain ]]; then
  echo 'Usage: verify-stage6-ha.sh pod | drain WORKER' >&2
  exit 2
fi
k --request-timeout=10s -n hostel get deploy complaint -o json |
  jq -e '(.status.readyReplicas // 0) >= 2' >/dev/null
curl -fsS --max-time 10 "$base/api/categories" >/dev/null
if [[ $mode == drain ]]; then
  [[ -n $node ]] || { echo 'Pass an explicit worker name.' >&2; exit 2; }
  database_node=$(k -n hostel get pod postgres-0 -o jsonpath='{.spec.nodeName}')
  [[ -n $database_node && $node != "$database_node" ]] || { echo 'The PostgreSQL node cannot be drained.' >&2; exit 2; }
  k get node "$node" -o json | jq -e '
    .metadata.labels["hostel.platform/pool"] == "workers"
    and (.metadata.labels | has("node-role.kubernetes.io/control-plane") | not)
    and (.metadata.labels | has("node-role.kubernetes.io/master") | not)
    and (.spec.unschedulable != true)
    and any(.status.conditions[]; .type == "Ready" and .status == "True")
  ' >/dev/null || { echo 'Choose a ready, schedulable worker.' >&2; exit 2; }
  blockers=$(k -n hostel get pdb -o json | jq -r '.items[] | select((.status.disruptionsAllowed // 0) < 1) | .metadata.name')
  if [[ -n $blockers ]]; then
    printf 'Increase replicas for the blocked workloads through Git before draining:\n%s\n' "$blockers" >&2
    exit 2
  fi
fi

load_pid=
restore=0
cleanup() {
  if [[ -n $load_pid ]]; then kill "$load_pid" 2>/dev/null || true; fi
  if (( restore )); then
    k uncordon "$node" || echo "Uncordon $node after the Kubernetes API recovers." >&2
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
RAMP_UP=30s SURGE_HOLD=2m30s RAMP_DOWN=20s k6 run --quiet -e "BASE_URL=$base" "$root/k6/load.js" &
load_pid=$!
sleep 45
kill -0 "$load_pid"
fault_status=0
if [[ $mode == pod ]]; then
  victim=$(k -n hostel get pods -l app.kubernetes.io/name=complaint -o json | jq -ber '
    [.items[] | select(.metadata.deletionTimestamp == null and any(.status.conditions[]?; .type == "Ready" and .status == "True"))]
    | select(length >= 2) | .[0].metadata.name')
  k -n hostel delete pod "$victim" --wait=false || fault_status=$?
else
  restore=1
  k drain "$node" --ignore-daemonsets --delete-emptydir-data --timeout=90s || fault_status=$?
fi
load_status=0
wait "$load_pid" || load_status=$?
load_pid=
if (( restore )); then
  k uncordon "$node"
  restore=0
fi
(( fault_status == 0 && load_status == 0 ))
k -n hostel rollout status deployment/complaint --timeout=90s
curl -fsS --max-time 10 "$base/api/categories" >/dev/null
echo 'Fault action completed and k6 kept more than 99% of requests successful.'
