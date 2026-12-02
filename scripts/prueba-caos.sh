#!/usr/bin/env bash
# Rompe la API a propósito y comprueba que el monitoreo lo detecta: verifica que ApiErroresAltos esté inactiva,
# activa el modo caos (50 % de errores), genera tráfico y espera a que la alerta pase a firing. Después repara la
# API y espera a que la alerta se resuelva. Así falla tanto una alerta que nunca dispara como una que no se apaga.
set -euo pipefail
: "${API_TOKEN:?Falta API_TOKEN (lo deja scripts/cifrar-secreto.sh)}"

kubectl -n dev port-forward svc/api 18080:80 >/dev/null 2>&1 &
pf_api=$!
prom_svc=$(kubectl -n monitoreo get svc -l app=kube-prometheus-stack-prometheus -o jsonpath='{.items[0].metadata.name}')
kubectl -n monitoreo port-forward "svc/${prom_svc}" 19090:9090 >/dev/null 2>&1 &
pf_prom=$!
trafico=
trap 'kill $pf_api $pf_prom $trafico 2>/dev/null || true' EXIT
sleep 3

# Estado de ApiErroresAltos según Prometheus; si la conexión falla devuelve "sin-datos" y el bucle reintenta
alerta() {
  curl -s "http://127.0.0.1:19090/api/v1/alerts" \
    | jq -r '[.data.alerts[] | select(.labels.alertname=="ApiErroresAltos")][0].state // "inactiva"' 2>/dev/null \
    || echo sin-datos
}

# espera <estado> <intentos>: consulta cada 10 s hasta que la alerta tenga ese estado
espera() {
  for _ in $(seq 1 "$2"); do
    estado=$(alerta)
    echo "   +${SECONDS} s ApiErroresAltos: ${estado}" # tiempo transcurrido, sin horas en la evidencia pública
    [ "$estado" = "$1" ] && return 0
    sleep 10
  done
  return 1
}

echo "1) Prometheus descubrió la API:"
for i in $(seq 1 30); do
  up=$(curl -s "http://127.0.0.1:19090/api/v1/query" --data-urlencode 'query=up{namespace="dev",service="api"} == 1' \
    | jq -r '.data.result | length' 2>/dev/null || true)
  [ "${up:-0}" -gt 0 ] && { echo "   Prometheus ya raspa ${up} pod(s) de la API"; break; }
  [ "$i" = 30 ] && { echo "Prometheus no encontró la API" >&2; exit 1; }
  sleep 5
done

echo "2) Control: sin falla, la alerta tiene que estar inactiva:"
espera inactiva 6 || { echo "La alerta está activa sin falla: daría falsas alarmas" >&2; exit 1; }

echo "3) Activo el modo caos (50 % de errores):"
curl -fsS -X POST -H "Authorization: Bearer ${API_TOKEN}" "http://127.0.0.1:18080/admin/caos?tasa=0.5"; echo

# Tráfico continuo. kubectl port-forward a un Service se engancha a un solo pod: el mismo que recibió el modo caos,
# así que la proporción de errores ronda el 50 % (muy por encima del umbral de 5 %).
( while true; do curl -s -o /dev/null http://127.0.0.1:18080/ || true; sleep 0.05; done ) &
trafico=$!

echo "4) Espero que ApiErroresAltos pase a firing (hasta 6 min):"
espera firing 36 || { echo "La alerta no se disparó: el monitoreo no detecta la falla" >&2; exit 1; }
curl -s "http://127.0.0.1:19090/api/v1/alerts" \
  | jq '[.data.alerts[] | select(.labels.alertname=="ApiErroresAltos")][0] | {estado: .state, valor: .value, runbook: .annotations.runbook_url}'

echo "5) Reparo la API (tasa 0) en todos los pods:"
for pod in $(kubectl -n dev get pods -l app.kubernetes.io/name=api -o name); do
  kubectl -n dev port-forward "$pod" 18081:8080 >/dev/null 2>&1 & pf=$!; sleep 2
  curl -fsS -X POST -H "Authorization: Bearer ${API_TOKEN}" "http://127.0.0.1:18081/admin/caos?tasa=0" >/dev/null
  kill $pf
done

echo "6) Espero que la alerta se resuelva con la API sana (hasta 5 min):"
espera inactiva 30 || { echo "La alerta no se resolvió: seguiría sonando después del arreglo" >&2; exit 1; }
echo "Prueba de caos OK: la alerta estaba inactiva, se disparó con la falla (con su runbook) y se resolvió al repararla."
