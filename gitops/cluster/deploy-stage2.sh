#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
app=${HOSTEL_APP_DIR:-"$root/../hostel-complaint-system"}
tag=${HOSTEL_IMAGE_TAG:-$(git -C "$app" rev-parse --short HEAD)}
org=${HOSTEL_GHCR_ORG:-hostel-demo}
sealed=${HOSTEL_SEALED_VALUES:-"$root/secrets/stage2.values.json"}
k() { kubectl --context k3d-hostel -n hostel "$@"; }
h() { helm --kube-context k3d-hostel -n hostel "$@"; }

local_platform=()
if [[ ${HOSTEL_USE_GHCR:-0} != 1 ]]; then
  local_platform=(-f "$root/cluster/platform-local.yaml")
fi

# Adopt Stage 1 Secrets while preserving the live PostgreSQL and JWT credentials.
for name in hostel-jwt postgres-bootstrap login-db; do
  k annotate secret "$name" sealedsecrets.bitnami.com/managed=true --overwrite
done
init_sql="$app/db/init.sql"
if command -v cygpath >/dev/null 2>&1; then
  init_sql=$(cygpath -m "$init_sql")
fi
h upgrade --install platform "$root/charts/platform" --set-file "postgres.initSQL=$init_sql" \
  -f "$sealed" "${local_platform[@]}" --set stage2.enabled=true \
  --set-string "cronjobs.image=ghcr.io/$org/cronjobs:$tag" --wait --timeout 6m
k wait --for=condition=Synced sealedsecret --all --timeout=180s

sql() { k exec -i postgres-0 -- psql -Xq -v ON_ERROR_STOP=1 -U hostel_owner -d hostel; }
sed -E "s/(CREATE ROLE job_[a-z_]+ LOGIN) PASSWORD '[^']*';/\1;/" "$app/db/02-cronjobs.sql" | sql
{
  printf 'BEGIN;\n'
  for name in login register user hostel category staff complaint priority assignment status notification feedback announcement report escalate daily-report; do
    case $name in
      escalate) role=job_escalate ;;
      daily-report) role=job_daily_report ;;
      *) role=svc_$name ;;
    esac
    password=$(k get secret "$name-db" -o jsonpath='{.data.PGPASSWORD}' | base64 -d)
    if [[ ! $password =~ ^[a-f0-9]{48}$ ]]; then
      echo "Unexpected generated credential format for $name-db" >&2
      exit 1
    fi
    printf "ALTER ROLE %s PASSWORD '%s';\n" "$role" "$password"
  done
  printf 'COMMIT;\n'
} | sql

for values in "$root"/services/*/values.yaml; do
  service=$(basename "$(dirname "$values")")
  overlay=()
  if [[ ${HOSTEL_USE_GHCR:-0} != 1 ]]; then
    overlay=(-f "$root/cluster/local-services/$service.yaml")
  fi
  h upgrade --install "$service" "$root/charts/microservice" -f "$values" "${overlay[@]}" \
    --set-string "image.repository=ghcr.io/$org/$service" --set-string "image.tag=$tag"
done
k wait --for=condition=Available deployment --all --timeout=360s
