# Plataforma completa en tu máquina: kind + registry local + Flux + monitoreo + API, y la prueba de caos.
# Requiere Docker, kind, kubectl, helm, flux, sops, age, curl y jq. Se puede correr más de una vez.
# El CI corre este mismo `make desplegar` (con la imagen ya verificada en lugar de `make imagen`).
# TAG = huella de lo que entra en la imagen: si editás app/, cambia el tag y Kubernetes despliega la imagen nueva.
TAG ?= $(shell cat app/Dockerfile app/requirements.txt app/servidor.py | git hash-object --stdin | cut -c1-12)
REGISTRY ?= localhost:5001
.PHONY: cluster imagen desplegar caos grafana destruir todo

cluster: ## Clúster kind con un registry local enganchado (kind-registry:5000 adentro, localhost:5001 afuera)
	bash scripts/kind-local.sh

imagen:
	docker build -t $(REGISTRY)/api:$(TAG) app
	docker push $(REGISTRY)/api:$(TAG)

desplegar: imagen ## Flux, secreto cifrado, chart y configuración como artefactos OCI; espera a que todo esté listo
	flux install --timeout=5m
	bash scripts/cifrar-secreto.sh
	kubectl -n flux-system create configmap version-app --from-literal=IMAGE_TAG=$(TAG) --dry-run=client -o yaml | kubectl apply -f -
	rm -rf /tmp/chart && helm package charts/api -d /tmp/chart && helm push /tmp/chart/api-*.tgz oci://$(REGISTRY)/charts --plain-http
	flux push artifact oci://$(REGISTRY)/plataforma:actual --path=. --insecure-registry \
	  --source="$$(git remote get-url origin)" --revision="$$(git rev-parse --abbrev-ref HEAD)@sha1:$$(git rev-parse HEAD)"
	kubectl apply -f clusters/kind/plataforma.yaml
	kubectl -n flux-system wait kustomization/infra --for=condition=ready --timeout=12m
	kubectl -n flux-system wait kustomization/apps --for=condition=ready --timeout=6m
	kubectl -n dev rollout status deploy/api --timeout=3m

caos: ## Rompe la API y comprueba que la alerta se dispara y se resuelve (necesita API_TOKEN del secreto)
	API_TOKEN=$$(kubectl -n dev get secret api-token -o jsonpath='{.data.API_TOKEN}' | base64 -d) bash scripts/prueba-caos.sh

grafana: ## Grafana en http://localhost:3000 (usuario admin)
	kubectl -n monitoreo port-forward svc/grafana 3000:80

destruir:
	kind delete cluster --name plataforma; docker rm -f kind-registry

todo: cluster desplegar caos
