#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
expected=$(
  for file in "$root"/services/*/values.yaml; do basename "$(dirname "$file")"; done |
    jq -R . | jq -s 'sort'
)
k() { kubectl --context k3d-hostel "$@"; }
k --request-timeout=10s get namespace argocd >/dev/null
for i in $(seq 1 72); do
  if k -n argocd get applications -o json | jq -e --argjson expected "$expected" '
    ([.items[] | select(.metadata.labels["app.kubernetes.io/part-of"] == "hostel-services") | .metadata.name] | sort) == $expected
    and all(.items[] | select(
      .metadata.labels["app.kubernetes.io/part-of"] == "hostel-services"
      or (.metadata.name | IN("hostel-root", "hostel-platform", "hostel-monitoring", "hostel-sealed-secrets"))
    ); .status.sync.status == "Synced" and .status.health.status == "Healthy")
    and ([.items[] | .metadata.name | select(IN("hostel-root", "hostel-platform", "hostel-monitoring", "hostel-sealed-secrets"))] | length) == 4
  ' >/dev/null; then
    k -n argocd get applications
    exit 0
  fi
  sleep 5
done
k -n argocd get applications
echo 'Timed out waiting for the Hostel Applications to be healthy and synchronized' >&2
exit 1
