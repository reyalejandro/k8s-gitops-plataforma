#!/usr/bin/env bash
# Genera el token de la API, lo cifra con SOPS + age en apps/dev/secreto.sops.yaml y carga la clave privada
# en el clúster (secreto sops-age) para que Flux pueda descifrarlo. El token en claro no se escribe en el repo
# (en GitHub Actions queda en $GITHUB_ENV, enmascarado, para la prueba de caos).
# En un equipo real: el archivo cifrado se commitea y la clave age vive en un gestor de secretos.
set -euo pipefail
cd "$(dirname "$0")/.."

# age-keygen se niega a pisar un archivo existente: la clave va a un directorio temporal nuevo
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
clave="$dir/age.agekey"
age-keygen -o "$clave"
publica=$(grep -o 'age1[0-9a-z]*' "$clave")

# Si el clúster ya tiene el token se reusa: los pods en marcha lo leyeron al arrancar y no se reinician
token=$(kubectl -n dev get secret api-token -o jsonpath='{.data.API_TOKEN}' 2>/dev/null | base64 -d || true)
[ -n "$token" ] || token=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
kubectl create secret generic api-token -n dev --from-literal=API_TOKEN="$token" --dry-run=client -o yaml \
  | grep -v creationTimestamp \
  | sops --encrypt --age "$publica" --encrypted-regex '^(data|stringData)$' --input-type yaml --output-type yaml /dev/stdin \
  > apps/dev/secreto.sops.yaml

kubectl create secret generic sops-age -n flux-system --from-file=age.agekey="$clave" --dry-run=client -o yaml | kubectl apply -f -
echo "Secreto cifrado en apps/dev/secreto.sops.yaml (clave pública ${publica})"
# El token se deja en una variable de GitHub Actions para la prueba de caos (enmascarado en los logs)
if [ -n "${GITHUB_ENV:-}" ]; then echo "::add-mask::${token}"; echo "API_TOKEN=${token}" >> "$GITHUB_ENV"; fi
