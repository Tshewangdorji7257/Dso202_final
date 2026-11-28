#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
port=${HOSTEL_HTTP_PORT:-8080}
if [[ ! $port =~ ^[1-9][0-9]{0,4}$ ]] || ((port > 65535)); then
  echo 'HOSTEL_HTTP_PORT must be a port from 1 to 65535' >&2
  exit 1
fi
running=$(docker container inspect -f '{{.State.Running}}' k3d-hostel-server-0 2>/dev/null || true)
if [[ -z $running ]]; then
  config=$(mktemp --suffix=.yaml)
  trap 'rm -f "$config"' EXIT
  sed "s/127.0.0.1:8080:80/127.0.0.1:${port}:80/" "$here/k3d.yaml" > "$config"
  volumes=()
  if [[ ${HOSTEL_LAPTOP_DISK:-0} == 1 ]]; then
    volumes=(--volume "$here/kubelet-laptop.conf:/var/lib/rancher/k3s/agent/etc/kubelet.conf.d/90-hostel-laptop.conf@server:*;agent:*")
  fi
  k3d cluster create --config "$config" --servers-memory 4g --agents-memory 4g "${volumes[@]}"
elif [[ $running == false ]]; then
  k3d cluster start hostel
fi
if [[ -z $(kubectl config get-contexts k3d-hostel -o name 2>/dev/null) ]]; then
  k3d kubeconfig merge hostel --kubeconfig-merge-default --kubeconfig-switch-context=false >/dev/null
fi
docker update --cpus 2 k3d-hostel-server-0 k3d-hostel-agent-0 k3d-hostel-agent-1 >/dev/null
kubectl_hostel() { kubectl --context k3d-hostel "$@"; }
kubectl_hostel wait --for=condition=Ready nodes --all --timeout=240s
kubectl_hostel label node k3d-hostel-server-0 hostel.platform/pool=database --overwrite
kubectl_hostel label nodes k3d-hostel-agent-0 k3d-hostel-agent-1 hostel.platform/pool=workers --overwrite
kubectl_hostel taint node k3d-hostel-server-0 hostel.platform/database=true:NoSchedule --overwrite
for namespace in hostel monitoring argocd; do
  kubectl_hostel create namespace "$namespace" --dry-run=client -o yaml | kubectl_hostel apply -f -
done
docker port k3d-hostel-serverlb 80/tcp
