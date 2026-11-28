#!/usr/bin/env bash
set -euo pipefail
base=${HOSTEL_BASE_URL:-http://127.0.0.1:8080}
k() { kubectl --context k3d-hostel "$@"; }
k --request-timeout=10s get namespace monitoring >/dev/null
scratch=$(mktemp -d)
forwarders=()
cleanup() {
  for pid in "${forwarders[@]}"; do kill "$pid" 2>/dev/null || true; done
  for log in "$scratch"/*.log; do [[ ! -f $log ]] || unlink "$log"; done
  rmdir "$scratch"
}
trap cleanup EXIT
forward() {
  kubectl --context k3d-hostel -n monitoring port-forward --address 127.0.0.1 \
    "svc/$1" "$2" >"$scratch/$1.log" 2>&1 &
  forwarders+=("$!")
}
forward kube-prometheus-stack-prometheus 19090:9090
forward loki 13100:3100
forward jaeger 16687:16686
forward hostel-grafana 13002:80
for i in $(seq 1 30); do
  if curl -fsS --max-time 4 http://127.0.0.1:19090/-/ready >/dev/null 2>&1 &&
     curl -fsS --max-time 4 http://127.0.0.1:13100/ready >/dev/null 2>&1 &&
     curl -fsS --max-time 4 http://127.0.0.1:16687/ >/dev/null 2>&1 &&
     curl -fsS --max-time 4 http://127.0.0.1:13002/api/health >/dev/null 2>&1; then
    break
  fi
  if (( i == 30 )); then
    cat "$scratch"/*.log >&2
    exit 1
  fi
  sleep 4
done

for service in frontend api-gateway category; do
  k -n hostel wait --for=jsonpath='{.data.OTEL_EXPORTER_OTLP_ENDPOINT}'=http://otel-collector.monitoring:4318 \
    "configmap/$service-config" --timeout=180s
  k -n hostel rollout status "deployment/$service" --timeout=180s
done

trace_id=$(openssl rand -hex 16)
curl -fsS --max-time 12 -H "traceparent: 00-$trace_id-$(openssl rand -hex 8)-01" "$base/api/categories" >/dev/null
for i in $(seq 1 36); do
  if curl -fsSG --max-time 5 http://127.0.0.1:19090/api/v1/query \
      --data-urlencode 'query=count(count by (service) (up{namespace="hostel"} == 1))' |
      jq -e '.data.result[0].value[1] == "16"' >/dev/null &&
     curl -fsSG --max-time 5 http://127.0.0.1:13100/loki/api/v1/query \
      --data-urlencode 'query=sum(count_over_time({namespace="hostel",service="frontend"}[24h]))' |
      jq -e '(.data.result[0].value[1] // "0" | tonumber) > 0' >/dev/null &&
     curl -fsS --max-time 5 "http://127.0.0.1:16687/api/v3/traces/$trace_id" |
      jq -e '[.. | objects | select(.key? == "service.name") | .value.stringValue] | unique | contains(["frontend","api-gateway","category"])' >/dev/null; then
    k -n monitoring get configmap hostel-observability-datasources
    echo "16 scraped services, frontend logs, healthy Grafana, and Jaeger trace $trace_id verified."
    exit 0
  fi
  sleep 5
done
echo 'Check Prometheus targets, Alloy/Loki logs, and OTel Collector/Jaeger logs.' >&2
exit 1
