#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
out=${HOSTEL_SEALED_VALUES:-"$root/secrets/stage2.values.json"}
k() { kubectl --context k3d-hostel -n hostel "$@"; }
seal() {
  kubeseal --context k3d-hostel --controller-name sealed-secrets-controller \
    --controller-namespace kube-system --cert "$tmp/cert.pem" -o json |
    jq '{key: .metadata.name, value: .spec.encryptedData}'
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kubeseal --context k3d-hostel --controller-name sealed-secrets-controller \
  --controller-namespace kube-system --fetch-cert > "$tmp/cert.pem"

{
  for name in hostel-jwt postgres-bootstrap; do
    k get secret "$name" -o json | seal
  done
  for name in login register user hostel category staff complaint priority assignment status notification feedback announcement report escalate daily-report; do
    case $name in
      escalate) role=job_escalate ;;
      daily-report) role=job_daily_report ;;
      *) role=svc_$name ;;
    esac
    if k get secret "$name-db" >/dev/null 2>&1; then
      k get secret "$name-db" -o json | seal
    elif [[ -f $out ]] && jq -e --arg name "$name-db" '.sealedSecrets.items[$name]' "$out" >/dev/null; then
      jq --arg name "$name-db" '{key:$name, value:.sealedSecrets.items[$name]}' "$out"
    else
      password=$(openssl rand -hex 24)
      printf 'PGPASSWORD=%s\nDATABASE_URL=postgresql://%s:%s@postgres:5432/hostel\n' \
        "$password" "$role" "$password" |
        jq -Rn --arg name "$name-db" '
          {apiVersion:"v1",kind:"Secret",metadata:{name:$name,namespace:"hostel"},
           stringData:([inputs | capture("^(?<key>[^=]+)=(?<value>.*)$")] | from_entries)}' | seal
    fi
  done
} | jq -s '{sealedSecrets:{items:from_entries}}' > "$tmp/values.json"
mkdir -p "$(dirname "$out")"
install -m 644 "$tmp/values.json" "$out"
printf 'Encrypted values written to %s\n' "$out"
