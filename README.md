# DSO202 Finals · Hostel Complaint System

The application and Docker Compose setup are in [`hostel-complaint-system/`](hostel-complaint-system/README.md). Kubernetes charts and the staged demo runbook are in [`gitops/`](gitops/README.md).

## Stage 1 · PostgreSQL and login

Run in Bash with Docker running. Install k3d 5.9.0, kubectl, Helm, OpenSSL, and jq. On Windows, use Git Bash with its default path conversion enabled.

```bash
cd gitops
bash cluster/lint-charts.sh
bash cluster/create-cluster.sh
bash cluster/deploy-stage1.sh
kubectl --context k3d-hostel -n hostel get pods,pvc -o wide
kubectl --context k3d-hostel -n hostel port-forward service/login 13000:3000
```

Expect PostgreSQL on the server, a bound 1 GiB claim, and one ready login pod on each agent. With the port-forward open, run in a second terminal:

```bash
curl -fsS http://127.0.0.1:13000/readyz
curl -fsS http://127.0.0.1:13000/api/auth/login \
  -H 'Content-Type: application/json' \
  --data '{"email":"student1@example.test","password":"DemoPass2026!"}' |
  jq -e '(.token | type == "string" and length > 0) and .user.role == "student"'
```

The authentication check prints `true`. If port 8080 is already in use, set `HOSTEL_HTTP_PORT=18081` before creating the cluster. If pods stay pending or cannot pull an image, see the [Stage 1 troubleshooting steps](gitops/README.md#troubleshooting).
