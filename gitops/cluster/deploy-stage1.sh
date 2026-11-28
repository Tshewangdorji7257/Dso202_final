#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
app=${HOSTEL_APP_DIR:-"$root/../hostel-complaint-system"}
tag=${HOSTEL_IMAGE_TAG:-$(git -C "$app" rev-parse --short HEAD)}
repository=${HOSTEL_LOGIN_REPOSITORY:-ghcr.io/hostel-demo/login}
image="$repository:$tag"
login_values=()
postgres=public.ecr.aws/docker/library/postgres:16.16-alpine
postgres_digest=public.ecr.aws/docker/library/postgres@sha256:f2f98726820d0342055351c6e9d36e705f5bfffb3dd53ff556325114b08afb6d
images=("$postgres")
k() { kubectl --context k3d-hostel -n hostel "$@"; }
h() { helm --kube-context k3d-hostel -n hostel "$@"; }

if [[ ${HOSTEL_USE_GHCR:-0} != 1 ]]; then
  source_image="hostel-complaint-system-login:$tag"
  if ! docker image inspect "$source_image" >/dev/null 2>&1; then
    docker build -t "$source_image" -f "$app/services/login/Dockerfile" "$app"
  fi
  docker tag "$source_image" "$image"
  images+=("$image")
  login_values=(-f "$root/cluster/login-local.yaml")
fi
if [[ -n ${HOSTEL_LOGIN_VALUES:-} ]]; then
  login_values+=(-f "$HOSTEL_LOGIN_VALUES")
fi
if ! docker image inspect "$postgres" >/dev/null 2>&1; then
  if docker image inspect "$postgres_digest" >/dev/null 2>&1; then
    docker tag "$postgres_digest" "$postgres"
  else
    docker pull "$postgres"
  fi
fi
if command -v cygpath >/dev/null 2>&1; then
  (
    archive=$(mktemp)
    trap 'rm -f "$archive"' EXIT
    platform=$(docker version --format 'linux/{{.Server.Arch}}')
    docker image save --platform "$platform" -o "$(cygpath -w "$archive")" "${images[@]}"
    for node in k3d-hostel-server-0 k3d-hostel-agent-0 k3d-hostel-agent-1; do
      docker exec -i "$node" ctr -n k8s.io images import --platform "$platform" - < "$archive"
    done
  )
else
  k3d image import -c hostel "${images[@]}"
fi

if ! k get secret hostel-jwt >/dev/null 2>&1; then
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: hostel-jwt\nstringData:\n  JWT_SECRET: "%s"\n' \
    "$(openssl rand -hex 32)" | k create -f -
fi
if ! k get secret postgres-bootstrap >/dev/null 2>&1; then
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: postgres-bootstrap\nstringData:\n  POSTGRES_DB: hostel\n  POSTGRES_USER: hostel_owner\n  POSTGRES_PASSWORD: "%s"\n  LOGIN_DB_PASSWORD: "%s"\n' \
    "$(openssl rand -hex 24)" "$(openssl rand -hex 24)" | k create -f -
fi
if ! k get secret login-db >/dev/null 2>&1; then
  login_password=$(k get secret postgres-bootstrap -o jsonpath='{.data.LOGIN_DB_PASSWORD}' | base64 -d)
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: login-db\nstringData:\n  PGPASSWORD: "%s"\n  DATABASE_URL: "postgresql://svc_login:%s@postgres:5432/hostel"\n' \
    "$login_password" "$login_password" | k create -f -
fi

init_sql="$app/db/init.sql"
if command -v cygpath >/dev/null 2>&1; then
  init_sql=$(cygpath -m "$init_sql")
fi
h upgrade --install platform "$root/charts/platform" --set-file "postgres.initSQL=$init_sql" --wait --timeout 6m
h upgrade --install login "$root/charts/microservice" -f "$root/services/login/values.yaml" \
  "${login_values[@]}" --set-string "image.repository=$repository" \
  --set-string "image.tag=$tag" --wait --timeout 5m
