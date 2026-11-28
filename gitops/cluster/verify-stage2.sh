#!/usr/bin/env bash
set -euo pipefail
base=${HOSTEL_BASE_URL:-http://127.0.0.1:8080}
k() { kubectl --context k3d-hostel -n hostel "$@"; }

k get deployment -o json | jq -e '.items | length == 16' >/dev/null
k wait --for=condition=Available deployment --all --timeout=180s
k get ingress,cronjobs,networkpolicies
curl -fsS "$base/" | grep -q '<title>Hostel Complaints</title>'
curl -fsS "$base/api/categories" | jq -e 'length == 4' >/dev/null
token=$(curl -fsS "$base/api/auth/login" -H 'Content-Type: application/json' \
  -d '{"email":"student1@example.test","password":"DemoPass2026!"}' | jq -er '.token')
curl -fsS "$base/api/users/me" -H "Authorization: Bearer $token" |
  jq -e '.role == "student"' >/dev/null
curl -fsS "$base/api/complaints" -H "Authorization: Bearer $token" |
  jq -e 'type == "array"' >/dev/null

k exec deployment/frontend -- node -e '
async function main() {
  const response = await fetch("http://api-gateway:3000/api/categories", {signal: AbortSignal.timeout(4000)});
  if (!response.ok) throw new Error("Gateway must be reachable");
  const address = await require("node:dns").promises.lookup("login");
  if (!address.address) throw new Error("Login service DNS must resolve");
  try {
    await fetch("http://login:3000/healthz", {signal: AbortSignal.timeout(3000)});
  } catch (err) {
    if (err.name === "TimeoutError" || ["ECONNREFUSED", "ETIMEDOUT"].includes(err.cause?.code)) return;
    throw err;
  }
  throw new Error("NetworkPolicy allowed frontend to reach login directly");
}
main().catch(err => { console.error(err); process.exitCode = 1; });'

if [[ ${HOSTEL_VERIFY_JOBS:-0} == 1 ]]; then
  for cron in escalate daily-report; do
    job="$cron-check-$(date +%s)"
    k create job --from="cronjob/$cron" "$job"
    k wait --for=condition=Complete "job/$job" --timeout=180s
    successful_pod=$(k get pod -l "batch.kubernetes.io/job-name=$job" \
      --field-selector status.phase=Succeeded -o jsonpath='{.items[0].metadata.name}')
    k logs "$successful_pod" -c job
    k delete job "$job"
  done
fi
echo 'Stage 2 ingress, authentication, complaint reads, and default-deny verified.'
