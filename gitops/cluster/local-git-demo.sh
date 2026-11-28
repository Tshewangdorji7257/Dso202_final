#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
demo=$(mktemp -d "${TMPDIR:-/tmp}/hostel-gitops-demo.XXXXXX")
chmod 755 "$demo"
mkdir "$demo/public"
git init --bare --initial-branch=main "$demo/public/hostel-gitops.git"
git -C "$demo/public/hostel-gitops.git" config receive.denyNonFastForwards true
git clone "$demo/public/hostel-gitops.git" "$demo/worktree"
tar -C "$root" --exclude=.git -cf - . | tar -C "$demo/worktree" -xf -
git -C "$demo/worktree" config user.name 'Hostel Local Demo'
git -C "$demo/worktree" config user.email 'hostel-local-demo@example.test'
if command -v cygpath >/dev/null 2>&1; then
  server_name="hostel-gitops-demo-$(date +%s)"
  docker build -q -t hostel-gitops-http:1 -f - "$root/cluster" <<'DOCKERFILE'
FROM python:3.12.12-alpine3.22
RUN apk add --no-cache git-daemon
COPY serve-demo-git.py /serve-demo-git.py
ENTRYPOINT ["python", "/serve-demo-git.py"]
DOCKERFILE
  MSYS_NO_PATHCONV=1 docker run -d --name "$server_name" --network k3d-hostel \
    --mount "type=bind,source=$(cygpath -w "$demo"),target=/demo" \
    hostel-gitops-http:1 0.0.0.0 /demo/public /demo/port >/dev/null
  address=$(docker inspect --format '{{(index .NetworkSettings.Networks "k3d-hostel").IPAddress}}' "$server_name")
  server_pid=$server_name
  python_command=python
else
  address=$(docker network inspect k3d-hostel --format '{{(index .IPAM.Config 0).Gateway}}')
  nohup python3 "$root/cluster/serve-demo-git.py" "$address" "$demo/public" "$demo/port" \
    > "$demo/git-http.log" 2>&1 < /dev/null &
  server_pid=$!
  python_command=python3
fi

sealed=${HOSTEL_SEALED_VALUES:-"$root/secrets/stage2.values.json"}
cp "$sealed" "$demo/worktree/secrets/stage2.values.json"
tag=${HOSTEL_IMAGE_TAG:-$(git -C "$root/../hostel-complaint-system" rev-parse --short HEAD)}
services=$(for values in "$root"/services/*/values.yaml; do basename "$(dirname "$values")"; done | jq -R . | jq -sc '. + ["cronjobs"]')
CHANGED_IMAGES="$services" GHCR_ORG=hostel-demo IMAGE_TAG="$tag" \
  "$python_command" "$root/../hostel-complaint-system/ci/update-gitops.py" "$demo/worktree"
cat > "$demo/worktree/cluster/stage3-services.yaml" <<'YAML'
autoscaling:
  enabled: false
YAML
sed -i 's@cluster/observability.yaml@cluster/stage3-services.yaml@' "$demo/worktree/argocd/appset.yaml"
sed -i '/^complaintMetricGrant:/,+1 s/enabled: true/enabled: false/' "$demo/worktree/cluster/gitops-platform.yaml"
sed -i "s/include: '\*.yaml'/include: 'sealed-secrets.yaml'/" "$demo/worktree/argocd/monitoring.yaml"
for i in $(seq 1 20); do
  [[ ! -s $demo/port ]] || break
  sleep 1
done
url="http://$address:$(cat "$demo/port")/hostel-gitops.git"
"$demo/worktree/cluster/configure-argocd-repo.sh" "$url"
git -C "$demo/worktree" add .
git -C "$demo/worktree" commit -m 'Bootstrap Hostel GitOps'
git -C "$demo/worktree" push origin main
kubectl --context k3d-hostel apply --server-side --field-manager=hostel-gitops -f "$demo/worktree/argocd/wave-health.yaml"
kubectl --context k3d-hostel apply -f "$demo/worktree/argocd/root.yaml"
printf 'GitOps worktree: %s\nGit endpoint: %s\nGit server: %s\n' "$demo/worktree" "$url" "$server_pid"
