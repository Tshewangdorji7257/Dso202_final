#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
app=${HOSTEL_APP_DIR:-"$root/../hostel-complaint-system"}
tag=${HOSTEL_IMAGE_TAG:-$(git -C "$app" rev-parse --short HEAD)}
org=${HOSTEL_GHCR_ORG:-hostel-demo}
services=("$@")
if (( "${#services[@]}" == 0 )); then
  for path in "$root"/services/*/values.yaml; do
    services+=("$(basename "$(dirname "$path")")")
  done
  services+=(cronjobs)
fi
compose_targets=()
for service in "${services[@]}"; do
  if [[ $service == cronjobs ]]; then
    compose_targets+=(escalate)
  elif [[ -f $app/services/$service/package.json && -f $root/services/$service/values.yaml && $service != */* ]]; then
    compose_targets+=("$service")
  else
    echo "Unknown service: $service" >&2
    exit 1
  fi
done
if [[ -f $app/Dockerfile ]]; then
  for service in "${services[@]}"; do
    if [[ $service == cronjobs ]]; then
      docker build -f "$app/cronjobs/Dockerfile" -t "hostel-complaint-system/cronjobs:$tag" "$app"
    else
      docker build --build-arg "SVC=$service" -t "hostel-complaint-system-$service:$tag" "$app"
    fi
  done
else
  IMAGE_TAG="$tag" docker compose -f "$app/docker-compose.yml" build "${compose_targets[@]}"
fi
if command -v cygpath >/dev/null 2>&1; then
  archive=$(mktemp)
  trap 'rm -f "$archive"' EXIT
  platform=$(docker version --format 'linux/{{.Server.Arch}}')
  images=()
  for service in "${services[@]}"; do
    source="hostel-complaint-system-$service:$tag"
    [[ $service != cronjobs ]] || source="hostel-complaint-system/cronjobs:$tag"
    target="ghcr.io/$org/$service:$tag"
    docker tag "$source" "$target"
    images+=("$target")
  done
  docker image save --platform "$platform" -o "$(cygpath -w "$archive")" "${images[@]}"
  for node in k3d-hostel-agent-0 k3d-hostel-agent-1; do
    docker exec -i "$node" ctr -n k8s.io images import --platform "$platform" - < "$archive"
  done
  exit 0
fi

registry="hostel-image-import-$$"
config=$(mktemp -d)
push_tags=()
cleanup() {
  docker stop "$registry" >/dev/null 2>&1 || true
  if (("${#push_tags[@]}")); then docker image rm "${push_tags[@]}" >/dev/null 2>&1 || true; fi
  rm -rf "$config"
}
trap cleanup EXIT

docker run --rm -d --name "$registry" --network k3d-hostel \
  -p 127.0.0.1::5000 public.ecr.aws/docker/library/registry:2.8.3 >/dev/null
endpoint=$(docker port "$registry" 5000/tcp)
docker_socket=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}
platform=$(docker version --format '{{.Server.Os}}/{{.Server.Arch}}')

for service in "${services[@]}"; do
  source="hostel-complaint-system-$service:$tag"
  [[ $service != cronjobs ]] || source="hostel-complaint-system/cronjobs:$tag"
  published="$endpoint/$service:$tag"
  docker tag "$source" "$published"
  push_tags+=("$published")
  DOCKER_HOST="$docker_socket" DOCKER_CONFIG="$config" docker push "$published"
done

import_node() {
  local node=$1 service source target tags
  for service in "${services[@]}"; do
    source="$registry:5000/$service:$tag"
    target="ghcr.io/$org/$service:$tag"
    docker exec "$node" ctr -a /run/k3s/containerd/containerd.sock -n k8s.io \
      images pull --plain-http --platform "$platform" "$source"
    docker exec "$node" ctr -a /run/k3s/containerd/containerd.sock -n k8s.io \
      images tag --force "$source" "$target"
  done
  tags=$(docker exec "$node" ctr -a /run/k3s/containerd/containerd.sock -n k8s.io images ls -q)
  for service in "${services[@]}"; do
    grep -Fxq "ghcr.io/$org/$service:$tag" <<< "$tags" || return 1
  done
}
import_node k3d-hostel-agent-0
import_node k3d-hostel-agent-1
