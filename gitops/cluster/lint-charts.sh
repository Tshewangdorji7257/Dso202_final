#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname -- "${BASH_SOURCE[0]}")/.."
for values in services/*/values.yaml; do
  service=${values%/values.yaml}
  service=${service#services/}
  helm lint charts/microservice -f "$values"
  helm template "$service" charts/microservice -n hostel -f "$values" >/dev/null
  helm template "$service" charts/microservice -n hostel -f "$values" \
    -f "cluster/local-services/$service.yaml" -f cluster/observability.yaml >/dev/null
done
for service in complaint notification api-gateway announcement; do
  helm template "$service" charts/microservice -n hostel -f "services/$service/values.yaml" \
    --set autoscaling.enabled=true --set serviceMonitor.enabled=true >/dev/null
done
helm lint charts/platform
helm template platform charts/platform -n hostel >/dev/null
helm lint charts/platform -f cluster/platform-local.yaml -f cluster/gitops-platform.yaml -f secrets/stage2.values.json
helm template platform charts/platform -n hostel -f cluster/platform-local.yaml \
  -f cluster/gitops-platform.yaml -f secrets/stage2.values.json >/dev/null
