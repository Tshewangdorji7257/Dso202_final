#!/usr/bin/env bash
set -euo pipefail
python_command=python3
if command -v cygpath >/dev/null 2>&1; then
  python_command=python
fi
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
checkout=${1:?pass the demo GitOps worktree printed by local-git-demo.sh}
app=${HOSTEL_APP_DIR:-"$root/../hostel-complaint-system"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
k() { kubectl --context k3d-hostel "$@"; }

k -n argocd get app login -o json | jq -e '.status.sync.status == "Synced" and .status.health.status == "Healthy"' >/dev/null
app_root=$(git -C "$app" rev-parse --show-toplevel)
app_prefix=$(git -C "$app" rev-parse --show-prefix)
git clone --quiet --local "$app_root" "$tmp/code"
demo_app="$tmp/code/${app_prefix%/}"
printf '\nLABEL org.opencontainers.image.description="Hostel GitOps rollout demo %s"\n' "$(date +%s)" >> "$demo_app/Dockerfile"
git -C "$demo_app" add -- Dockerfile
git -C "$tmp/code" -c user.name='Hostel Local Demo' -c user.email=hostel-local-demo@example.test \
  commit --quiet -m 'Build a new login image for the GitOps demo'
tag=$(git -C "$tmp/code" rev-parse --short HEAD)
HOSTEL_APP_DIR="$demo_app" HOSTEL_IMAGE_TAG="$tag" HOSTEL_GHCR_ORG=hostel-demo \
  "$root/cluster/import-stage2.sh" login

CHANGED_IMAGES='["login"]' GHCR_ORG=hostel-demo IMAGE_TAG="$tag" "$python_command" "$app/ci/update-gitops.py" "$checkout"
git -C "$checkout" add services/login/values.yaml
git -C "$checkout" commit -m "Deploy login $tag"
git -C "$checkout" push origin main
revision=$(git -C "$checkout" rev-parse HEAD)
for i in $(seq 1 72); do
  if k -n argocd get app login -o json | jq -e --arg sha "$revision" \
    '.status.sync.revision == $sha and .status.sync.status == "Synced" and .status.health.status == "Healthy"' >/dev/null; then
    image=$(k -n hostel get deployment login -o jsonpath='{.spec.template.spec.containers[0].image}')
    if [[ $image != "ghcr.io/hostel-demo/login:$tag" ]]; then
      echo "Unexpected login image: $image" >&2
      exit 1
    fi
    k -n hostel rollout status deployment/login --timeout=90s
    k -n hostel get pods -l app.kubernetes.io/name=login -o wide
    printf 'Argo CD rolled out %s from GitOps commit %s\n' "$image" "$revision"
    exit 0
  fi
  sleep 5
done
echo 'Timed out waiting for Argo CD to reconcile the pushed GitOps commit' >&2
exit 1
