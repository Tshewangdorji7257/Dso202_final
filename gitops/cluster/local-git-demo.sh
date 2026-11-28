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
address=$(docker network inspect k3d-hostel --format '{{(index .IPAM.Config 0).Gateway}}')
nohup python3 "$root/cluster/serve-demo-git.py" "$address" "$demo/public" "$demo/port" \
  > "$demo/git-http.log" 2>&1 < /dev/null &
server_pid=$!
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
printf 'GitOps worktree: %s\nGit endpoint: %s\nGit server PID: %s\n' "$demo/worktree" "$url" "$server_pid"
