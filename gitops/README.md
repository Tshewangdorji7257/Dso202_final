# Hostel GitOps platform

## Stage 1 · k3d, PostgreSQL, and login

Run these commands from the directory that contains both `gitops/` and `hostel-complaint-system/`. Use a running Docker daemon, k3d 5.9.0, Helm, kubectl, OpenSSL, and jq.

```bash
cd gitops
./cluster/lint-charts.sh
./cluster/create-cluster.sh
./cluster/deploy-stage1.sh
```

The cluster uses k3s `v1.35.5-k3s1` with Traefik. The server and each of the two agents have a Docker limit of 2 CPUs and 4 GiB. The script maps loopback port 8080 to Traefik through the k3d load balancer. If 8080 is taken on your machine, run `HOSTEL_HTTP_PORT=18081 ./cluster/create-cluster.sh` on initial creation. Rerunning the script preserves an existing cluster's port and data.

The deployment script imports the login image from the sibling app checkout, building it if needed, and imports PostgreSQL 16.16. Set `HOSTEL_APP_DIR` to use a different checkout. To use an already published public GHCR image that follows the specified `/ready`, `/health`, and `DATABASE_URL` contract:

```bash
HOSTEL_USE_GHCR=1 HOSTEL_LOGIN_REPOSITORY=ghcr.io/YOUR_ORG/login \
  HOSTEL_IMAGE_TAG=YOUR_PUBLISHED_GIT_SHA ./cluster/deploy-stage1.sh
```

The `hostel-demo` repositories in the service values are placeholders. The local path tags the imported image with the same repository name so it can start without a GHCR account. The local overlay uses the checkout's `/healthz`, `/readyz`, and PostgreSQL `PG*` environment variables. For a GHCR build from that same checkout, pass `HOSTEL_LOGIN_VALUES="$PWD/cluster/login-local.yaml"`. The Stage 1 bootstrap generates the JWT and database credentials in-cluster. The platform chart loads the application’s schema and demo accounts on an empty volume, removes the demo database role passwords from the rendered SQL, and sets a generated password for the login role.

### Verify

```bash
kubectl --context k3d-hostel get nodes -L hostel.platform/pool
kubectl --context k3d-hostel get namespaces hostel monitoring argocd
kubectl --context k3d-hostel -n kube-system rollout status deployment/traefik --timeout=300s
kubectl --context k3d-hostel -n hostel get pods,pvc -o wide
helm --kube-context k3d-hostel -n hostel list
docker inspect k3d-hostel-server-0 k3d-hostel-agent-0 k3d-hostel-agent-1 \
  --format '{{.Name}} cpu-nanos={{.HostConfig.NanoCpus}} memory-bytes={{.HostConfig.Memory}}'
```

Expect three ready nodes, PostgreSQL on the server, a bound 1 GiB claim, and one login replica on each agent. The CPU and memory values should be 2000000000 and 4294967296 for each node.

Port-forward login in one terminal. The frontend and application ingress arrive in Stage 2.

```bash
kubectl --context k3d-hostel -n hostel port-forward service/login 13000:3000
```

In another terminal:

```bash
curl -fsS http://127.0.0.1:13000/readyz
curl -fsS http://127.0.0.1:13000/api/auth/login \
  -H 'Content-Type: application/json' \
  --data '{"email":"student1@example.test","password":"DemoPass2026!"}' |
  jq -e '(.token | type == "string" and length > 0) and .user.role == "student"'
```

Use `/ready` for the GHCR contract image. The login check prints `true` when the seeded student can authenticate.

### Troubleshooting

- **Port already in use** — Choose `HOSTEL_HTTP_PORT=18081` before creating the cluster. Check the current mapping with `docker port k3d-hostel-serverlb 80/tcp`.
- **ImagePullBackOff** — Check `kubectl --context k3d-hostel -n hostel describe pod POD`. Match the imported tag to the Deployment, or check GHCR access. Use a public image for the GHCR command above.
- **Pending PVC or pod** — Inspect `kubectl --context k3d-hostel -n hostel get events --sort-by=.metadata.creationTimestamp`. Check the node pool labels, the server taint and toleration, and the `local-path-provisioner` in `kube-system`.
- **Login unready or HTTP 500** — Inspect `kubectl --context k3d-hostel -n hostel logs deployment/login` and `kubectl --context k3d-hostel -n hostel logs statefulset/postgres`. Database initialization runs on an empty PVC. Retain the bootstrap Secrets alongside the PVC so a rerun uses the same credentials.
- **Memory pressure** — Node limits are ceilings on a shared Docker host. Run Kubernetes without the separate Compose stack for the demo. A Docker VM needs additional memory beyond the workloads it runs, especially once monitoring and the load generator are active.
- **DiskPressure on a shared laptop filesystem** — Free disk space first. On a dedicated demo cluster with a large shared disk, `HOSTEL_LAPTOP_DISK=1 ./cluster/create-cluster.sh` uses a 5 GiB free-space floor for kubelet eviction. Set it on initial creation and keep additional headroom for image imports and PostgreSQL.
- **Two Docker daemons on Linux** — Keep the creation and deployment scripts on the same daemon. For native Docker, set `export DOCKER_HOST=unix:///var/run/docker.sock` before running both scripts.

## Stage 2 · all services, ingress, network isolation, and scheduled jobs

Use the same Docker daemon as Stage 1. On Windows, run the scripts in Git Bash with kubeseal on PATH, and omit the Linux socket export and Linux kubeseal download below. The commands preserve the PostgreSQL volume.

```bash
export DOCKER_HOST=unix:///var/run/docker.sock
cd gitops

SEAL_VERSION=0.37.0
SEAL_RELEASE="https://github.com/bitnami-labs/sealed-secrets/releases/download/v$SEAL_VERSION"
SEAL_BIN=$(mktemp -d)
curl -fsSL "$SEAL_RELEASE/kubeseal-$SEAL_VERSION-linux-amd64.tar.gz" |
  tar -xz -C "$SEAL_BIN" kubeseal
export PATH="$SEAL_BIN:$PATH"
kubectl --context k3d-hostel apply -f monitoring/manifests/sealed-secrets/controller.yaml
kubectl --context k3d-hostel -n kube-system rollout status deployment/sealed-secrets-controller --timeout=300s

./cluster/import-stage2.sh
./cluster/seal-stage2.sh
./cluster/deploy-stage2.sh
```

The import script uses `SVC` when the app checkout provides a root Dockerfile and falls back to the service-specific Compose Dockerfiles otherwise. On Windows, it imports a single-platform archive into both workers. On Linux, it uses a temporary loopback registry and verifies the tags on both workers. Set `HOSTEL_GHCR_ORG` and `HOSTEL_IMAGE_TAG` for another image namespace or tag. If matching public GHCR images already exist and implement the specified environment and probe contract, skip the import and use `HOSTEL_USE_GHCR=1 ./cluster/deploy-stage2.sh` with those variables.

The local overlays cover the checkout's `PG*` variables and probe paths, assignment's direct PostgreSQL access, the complaint-to-user and feedback-to-complaint calls, and the separate CronJob JS entry points. The generic chart keeps the requested contract. Only the frontend has an ingress route. The two schedules use Asia/Thimphu, with escalation every 30 minutes and the report at 20:00.

### Encrypt and verify credentials

`cluster/seal-stage2.sh` fetches the controller's public certificate and passes each Secret through `kubeseal`. The output at `secrets/stage2.values.json` contains ciphertext. It is bound to this controller key, namespace, and Secret name. Generate a different output file for a new cluster with `HOSTEL_SEALED_VALUES=/path/to/new.values.json` set for both scripts. Reuse the same values file for retries on the same cluster.

To seal the existing JWT and login database Secrets individually, run:

```bash
for name in hostel-jwt login-db; do
  kubectl --context k3d-hostel -n hostel get secret "$name" -o json |
    kubeseal --context k3d-hostel --controller-namespace kube-system \
      --controller-name sealed-secrets-controller --format yaml
done
kubectl --context k3d-hostel -n hostel get sealedsecrets
```

### Verify

```bash
kubectl --context k3d-hostel -n hostel get pods,svc,ingress,cronjob,pvc -o wide
HOSTEL_BASE_URL="http://$(docker port k3d-hostel-serverlb 80/tcp)" HOSTEL_VERIFY_JOBS=1 ./cluster/verify-stage2.sh
```

Use port 8080 on a cluster created without a host-port override. The verifier checks the frontend, login, complaint reads, and that frontend can reach the gateway but cannot bypass it to reach login. With the jobs flag, it runs both CronJobs on demand and removes the test Job objects. A normal daily summary is saved in PostgreSQL.

### Troubleshooting

- **Ingress returns 404 or 502** — Check the actual published port with `docker port k3d-hostel-serverlb 80/tcp`, then inspect Traefik with `kubectl --context k3d-hostel -n kube-system logs deploy/traefik`. Check frontend readiness and the endpoints for `service/frontend`.
- **SealedSecret reports a decryption error** — Use the controller that produced the ciphertext. On a new cluster, run the sealing step with a fresh output filename so an old file is never reused for missing credentials.
- **A service is blocked by policy** — Inspect its actual destination and labels. For the checkout images, keep `cluster/platform-local.yaml` and `cluster/local-services/` in the local deployment.
- **Pods are pending** — Check `kubectl --context k3d-hostel describe nodes` for disk or memory pressure. Release host resources before increasing the number of replicas.

## Stage 3 · Argo CD and GitHub Actions

Start with the working Stage 2 cluster, its PostgreSQL volume, and its Sealed Secrets key. Argo CD adopts the existing resources using the same Helm release names. Once adopted, change desired state in Git to avoid competing with automated self-healing.

Install the pinned Argo CD release:

```bash
kubectl --context k3d-hostel apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.3/manifests/install.yaml
kubectl --context k3d-hostel -n argocd rollout status deploy/argocd-repo-server --timeout=300s
kubectl --context k3d-hostel -n argocd rollout status deploy/argocd-applicationset-controller --timeout=300s
```

### Local Git proof

This demo needs the same Docker daemon as k3d and a working Stage 2 deployment. It starts a read-only Git HTTP endpoint on the native Docker bridge and seeds a separate GitOps worktree. It uses the imported image tags and live cluster's sealed ciphertext.

```bash
export DOCKER_HOST=unix:///var/run/docker.sock
./cluster/local-git-demo.sh
./cluster/verify-stage3.sh
./cluster/prove-local-rollout.sh /path/printed/as/GitOps-worktree
```

The proof creates a temporary app code commit that changes an image label, builds its login image with `SVC=login`, and imports the image to the workers. Then it pushes the new short-SHA tag to the local GitOps repository. Argo CD handles the Deployment update. The script checks the observed Git commit, exact image, and rollout status without a Kubernetes write after the Git push.

The local server PID and worktree path are printed. Keep the server running while Argo CD tracks this remote. After a reboot, start a new local demo or point the root app at your real Git remote. The ApplicationSet generates 16 Applications. The root first adopts Sealed Secrets through the monitoring parent, then waits for the database and credentials, then applies the ApplicationSet. Monitoring stack services are added in Stage 4.

### GitHub and GHCR

1. Publish `gitops/` as a separate GitHub repository with a `main` branch. Run `./cluster/configure-argocd-repo.sh https://github.com/YOUR_ORG/hostel-gitops.git`, then commit and push the generated repository URLs. Restrict writes to administrators and the CI bot. For a private repository, register its read credential with Argo CD before applying the root Application.
2. In the existing application repository, set Actions variable `GITOPS_REPOSITORY` to `YOUR_ORG/hostel-gitops` and secret `GITOPS_BOT_TOKEN` to a bot credential with Contents write access to that repository. Set `GHCR_ORG` if packages should use a different authorized organization. Set GHCR packages public or configure namespace image-pull credentials for private packages before syncing them.
3. Commit the application repo's `Dockerfile`, `ci/` scripts, and `.github/workflows/publish.yml`. Run the workflow with `workflow_dispatch` for the first full publish. Later pushes compare against the last promoted code revision, so skipped or failed runs are covered by the next release. CI runs the integration tests before publishing, then creates one GitOps commit with the published tags.
4. Apply the health configuration and root app after the Git remote and images are available:

```bash
kubectl --context k3d-hostel apply --server-side --field-manager=hostel-gitops -f argocd/wave-health.yaml
kubectl --context k3d-hostel apply -f argocd/root.yaml
./cluster/verify-stage3.sh
```

Push an app change to `main` and look for the resulting bot commit in the GitOps repository. Observe the sync and new pods with read-only commands:

```bash
kubectl --context k3d-hostel -n argocd get application login -w
kubectl --context k3d-hostel -n hostel get pods -l app.kubernetes.io/name=login -w
kubectl --context k3d-hostel -n hostel get deploy login \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

The GitOps repository's pull-request workflow lints and renders all service configurations and the platform chart without a sibling code checkout. PostgreSQL's chart contains the sanitized seed SQL. Keep it aligned with the application schema when changing that schema.

### Troubleshooting

- **Cluster disappears after reboot** — Compare `docker info --format '{{.DockerRootDir}}'` and `k3d cluster list` against the daemon that owns the Stage 2 cluster. Docker Desktop, Snap Docker, and system Docker have separate state. Point `DOCKER_HOST` at the correct socket and run `k3d cluster start hostel` if it is stopped. Avoid recreating it over an endpoint that cannot see the original PostgreSQL volume.
- **Root stays out of sync** — Inspect the root and `hostel-platform` Application conditions. Confirm the health configuration is loaded, the platform's StatefulSet is ready, and all SealedSecrets report `Synced=True`. Check the built-in Jobs separately for execution failures.
- **Git repo or image fetch fails** — Check the configured Git URL and Argo CD credentials first. For image errors, check the tag in the GitOps commit and the package visibility or local worker image tags. Polling can take a few minutes.
- **Bot push is rejected** — Verify token scope, target repository, and main-branch rules. If required reviews block direct commits, grant a scoped rule exception for the CI bot or adapt the workflow to open a pull request.

## Stage 4 · metrics, logs, and traces

Start with the Stage 3 Argo CD bootstrap and a reachable `k3d-hostel` cluster. Commit the Stage 4 GitOps files to the repository Argo CD tracks and push them to `main`. For a fresh local proof, `cluster/local-git-demo.sh` creates a worktree containing the current files and configures its Git URL.

```bash
kubectl --context k3d-hostel -n argocd get applications -w
kubectl --context k3d-hostel -n monitoring get pods,pvc,svc -o wide
HOSTEL_BASE_URL=http://127.0.0.1:18082 ./cluster/verify-stage4.sh
```

Use the application's actual Traefik port. The verifier checks the 16 service scrape targets, a recent frontend log in Loki, Grafana health, and a sampled request that spans frontend, gateway, and category in Jaeger. The log check expects a frontend log in the last 24 hours. A fresh rollout emits startup logs.

### Open the tools

Run each port-forward in its own terminal.

```bash
kubectl --context k3d-hostel -n monitoring port-forward svc/hostel-grafana 13002:80
kubectl --context k3d-hostel -n monitoring port-forward svc/kube-prometheus-stack-prometheus 19090:9090
kubectl --context k3d-hostel -n monitoring port-forward svc/jaeger 16687:16686
```

- **Grafana** at http://localhost:13002. Sign in as `admin` with the password from `kubectl --context k3d-hostel -n monitoring get secret hostel-grafana -o jsonpath='{.data.admin-password}' | base64 -d`. In Explore, select Loki and run `{namespace="hostel",service="frontend"}`. A JSON log with `traceId` or `trace_id` shows a Jaeger link when its trace is still in memory.
- **Prometheus** at http://localhost:19090. Query `up{namespace="hostel"}` or open **Status → Targets**. The ApplicationSet enables a 15-second ServiceMonitor for each service.
- **Jaeger** at http://localhost:16687. Select `frontend` after making an API request. The verification script prints a sampled trace ID that you can paste into the UI.

Prometheus retains up to 12 hours and caps stored blocks at 1,400 MB on a 2 GiB claim. Loki runs as one process on a 2 GiB filesystem claim and retains 24 hours. Alertmanager has a 256 MiB claim and a null receiver. Jaeger holds up to 2,000 traces in memory. The application samples 25% of requests that start a trace and honors the sampling decision of an incoming parent. Grafana loads labeled dashboards and data sources from ConfigMaps in `monitoring`.

### Troubleshooting

- **Missing targets** — Check `kubectl --context k3d-hostel -n hostel get servicemonitors` and confirm the generated Prometheus pod has `app.kubernetes.io/name=prometheus`, which the hostel scrape policy allows.
- **Loki has no logs** — Check the Alloy Deployment logs and confirm that `loki` is ready. Alloy reads the Kubernetes pod log API for the `hostel` namespace. Give it time to discover newly restarted pods.
- **No traces** — Confirm the service ConfigMap has `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.monitoring:4318`. Check the collector and Jaeger logs. Use the verifier to pass an explicit sampled parent.
- **Pending pods or claims** — Check node pressure and free disk space. The monitoring PVC requests total 4.25 GiB, in addition to PostgreSQL and image storage. On a machine with less physical RAM than the requested 12 GiB cluster ceiling, close other stacks or use a host with more headroom before running the load demo.

## Stage 5 · request-rate autoscaling

This stage adds Prometheus Adapter 5.3.0 and enables the HPAs below. Push the GitOps changes to Argo CD's tracked branch after Stage 4 is scraping the services. The adapter uses the existing public Prometheus-community OCI repository registration.

| Service | Replicas | Target |
| --- | --- | --- |
| complaint | 2–8 | 10 requests/s per pod |
| notification | 2–8 | 20 requests/s per pod |
| api-gateway | 2–6 | 25 requests/s per pod |
| announcement | 1–4 | 70% CPU utilization |

Prometheus Adapter discovers scraped pods from `up` and calculates a one-minute rate from `http_requests_total`. The current checkout exports `http_request_duration_seconds_count`, so the rule uses that histogram count when the counter is absent for a pod. It returns zero for scrapeable pods with no recent traffic and filters out the probe and metrics routes, including the checkout's `/healthz` and `/readyz`. Argo CD ignores replica drift on these four workloads so the HPAs can own the replica counts.

### Verify the custom metrics API

```bash
kubectl --context k3d-hostel -n monitoring rollout status deployment/prometheus-adapter --timeout=180s
kubectl --context k3d-hostel wait --for=condition=Available \
  apiservice/v1beta1.custom.metrics.k8s.io --timeout=120s
kubectl --context k3d-hostel get --raw \
  '/apis/custom.metrics.k8s.io/v1beta1/namespaces/hostel/pods/*/http_requests_per_second' |
  jq -r '.items[] | [.describedObject.name, .value] | @tsv'
kubectl --context k3d-hostel -n hostel get hpa
```

Metrics can be shown in milli-units. `10000m` means 10 requests/s. Allow at least two 15-second scrapes after services start and a 30-second adapter discovery cycle.

### Run the surge

From `gitops/`, watch the cluster in one terminal:

```bash
kubectl --context k3d-hostel -n hostel get hpa,pods -w
```

In another terminal, wait for two ready complaint replicas and run:

```bash
HOSTEL_BASE_URL=http://127.0.0.1:18082 ./cluster/verify-stage5.sh
```

Use port 8080 for a cluster with the default port mapping. The script starts the k6 surge, checks that complaint reaches eight ready replicas within 120 seconds, and requires the k6 failure rate to stay under 1%. To run the load script alone:

```bash
k6 run -e BASE_URL=http://127.0.0.1:18082 k6/load.js
```

The scenario signs in once and ramps to 80 virtual users in 30 seconds. It holds for 2m30s and ramps down in 20 seconds. Use a demo dataset because it creates complaints. `SURGE_VUS`, `THINK_TIME`, `RAMP_UP`, `SURGE_HOLD`, and `RAMP_DOWN` are configurable k6 environment values.

### Troubleshooting

- **Missing custom metric or `<unknown>`** — Check the APIService, the adapter logs, and the Prometheus `up{namespace="hostel"}` targets. Verify that requests are reaching the service and the time series have `namespace` and `pod` labels.
- **Complaint stops below eight replicas** — Check `kubectl --context k3d-hostel -n hostel describe hpa complaint`. Virtual users set concurrency. The scale-out result depends on measured requests/s, scrape timing, and the workers' ability to start pods. Aim for sustained traffic above 80 accepted complaint requests/s and check for pending pods or a saturated laptop.
- **HTTP 429 or k6 threshold failures** — Check the Traefik rate-limit Middleware, the observed request rate, and the available CPU. Use a higher think time if the load generator overshoots the ingress limit. If worker capacity is the constraint, stop other stacks before changing the cluster size.

## Stage 6 · dashboards, alerts, and availability demo

Stage 6 adds six Grafana dashboards under `dashboards/` and the Prometheus rule group under `alerts/`. The root app discovers them through the monitoring parent. Push those GitOps changes first and wait for `hostel-platform`, `hostel-dashboards`, and `hostel-alerts` to sync. The platform runs an idempotent hook granting the complaint role column-level access to room IDs and block IDs. Then publish the complaint counter change using the app CI workflow and wait for the image rollout. Confirm the grant before promoting the image:

```bash
kubectl --context k3d-hostel -n hostel exec postgres-0 -- \
  psql -XAt -U hostel_owner -d hostel -c "SELECT has_column_privilege('svc_complaint', 'rooms', 'block_id', 'SELECT');"
kubectl --context k3d-hostel -n monitoring get prometheusrule hostel
kubectl --context k3d-hostel -n monitoring get configmap hostel-dashboards
```

The counter uses numeric block and category IDs so repeated names across hostels remain distinct. It increments after a successful insert. If the lookup fails, the complaint still succeeds with a metric label of `unknown`, which the outage alert excludes. Resolve display names through `/api/hostels` and `/api/categories`.

### Demonstrate the alerts

Use the optional fixture to exercise the real rules with labeled synthetic metrics. It leaves the application and PostgreSQL untouched. The service and SLO dashboards exclude fixture HTTP traffic. The Alerts and SLO dashboard and Alertmanager can display the demo alerts. Alertmanager's null receiver is configured in the monitoring stack.

```bash
kubectl --context k3d-hostel apply -f monitoring/demo/alerts.yaml
kubectl --context k3d-hostel -n monitoring port-forward svc/kube-prometheus-stack-prometheus 19090:9090
```

In another terminal, poll for the five alert names:

```bash
curl -fsSG http://127.0.0.1:19090/api/v1/query \
  --data-urlencode 'query=ALERTS{alertstate="firing",demo="true"}' |
  jq -r '.data.result[].metric.alertname' | sort -u
```

| Alert | Demo stimulus | Expected delay after scraping starts |
| --- | --- | --- |
| PossibleOutage | Fixture complaints rise by one every five seconds | Around 30 seconds |
| HighErrorRate | Fixture frontend returns a synthetic 20% HTTP 5xx ratio | At least five minutes |
| PodRestarting | Synthetic restart counter rises every 20 seconds | Within roughly a minute |
| HPAAtMaximum | Fixture reports 8 replicas at an 8-replica ceiling | At least two minutes |
| SLOBurn | The same 20% errors exceed 14.4 times the 1% error budget in both windows | At least two minutes |

Allow one or two extra scrape and evaluation cycles. Remove the fixture after collecting evidence:

```bash
kubectl --context k3d-hostel delete -f monitoring/demo/alerts.yaml
```

To check delivery to Alertmanager before removing the fixture, forward `svc/kube-prometheus-stack-alertmanager` to `19093:9093` in the monitoring namespace. Run `curl -fsS http://127.0.0.1:19093/api/v2/alerts | jq -r '.[] | select(.labels.demo == "true") | .labels.alertname' | sort -u`.

To demonstrate a real PossibleOutage, submit one complaint using the workflow in the application README, wait at least two scrape intervals to establish a counter baseline, then submit ten more complaints under the same student and category within five minutes. Allow for newly observed pod series when comparing the raw complaint count to Prometheus `increase`.

### Delete a pod and drain a worker

Run each failure test separately. In one terminal, watch replacements and HPA status:

```bash
kubectl --context k3d-hostel -n hostel get hpa,pods -w
```

In another terminal, start the load and remove one ready complaint pod:

```bash
HOSTEL_BASE_URL=http://127.0.0.1:18082 ./cluster/verify-stage6-ha.sh pod
```

Before draining, run `./cluster/prepare-stage6-ha.sh` in the tracked GitOps worktree. Review, commit, and push the temporary replica changes and wait for all application PDBs to show `ALLOWED DISRUPTIONS` of at least one:

```bash
kubectl --context k3d-hostel -n hostel get pdb
kubectl --context k3d-hostel get nodes -L hostel.platform/pool
HOSTEL_BASE_URL=http://127.0.0.1:18082 ./cluster/verify-stage6-ha.sh drain k3d-hostel-agent-1
```

**Never drain the server node. PostgreSQL and its local volume live there.** The script checks the worker label, control-plane labels, and PostgreSQL placement before draining. It automatically uncordons the worker on exit. Monitoring components with worker-local volumes may be temporarily unavailable during the test. If drains fail for lack of capacity on one worker, reduce the demo surge or free worker capacity first. Revert the temporary replica commit after the test.

Both tests require a successful fault action and a k6 failure rate below 1%. Use port 8080 if your cluster uses its default port mapping.

### Demo checklist

1. Show the labeled nodes, PostgreSQL's server placement, and its bound PVC.
2. Open the frontend, sign in as a student, and submit a complaint.
3. Push a new code image and show the GitOps bot commit, Argo CD sync revision, and new pod.
4. Show Prometheus scrape targets, a Loki log, and a frontend-to-category Jaeger trace.
5. Show the custom metrics API and run the Stage 5 surge while watching the four HPAs.
6. Open all six dashboards and capture the five firing demo alerts.
7. Run the pod deletion and worker drain separately and save both k6 threshold summaries.
8. Verify the worker is schedulable, remove the alert fixture, and revert the temporary replicas.
