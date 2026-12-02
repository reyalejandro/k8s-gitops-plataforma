#!/usr/bin/env bash
# Clúster kind con un registry local (receta oficial de kind): adentro del clúster se llama kind-registry:5000
# y desde tu máquina, localhost:5001.
set -euo pipefail
docker inspect kind-registry >/dev/null 2>&1 || docker run -d --restart=always -p 127.0.0.1:5001:5000 --network bridge --name kind-registry registry:2@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373

# Se puede correr de nuevo: si el clúster ya existe, no lo vuelve a crear
kind get clusters 2>/dev/null | grep -x plataforma >/dev/null || cat <<'EOF' | kind create cluster --name plataforma --config=-
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
containerdConfigPatches:
  - |-
    [plugins."io.containerd.grpc.v1.cri".registry]
      config_path = "/etc/containerd/certs.d"
EOF

for nodo in $(kind get nodes --name plataforma); do
  docker exec "$nodo" mkdir -p /etc/containerd/certs.d/kind-registry:5000
  printf '[host."http://kind-registry:5000"]\n' | docker exec -i "$nodo" cp /dev/stdin /etc/containerd/certs.d/kind-registry:5000/hosts.toml
done
docker network connect kind kind-registry 2>/dev/null || true
echo "Clúster listo. Registry: localhost:5001 (afuera) y kind-registry:5000 (adentro)."
