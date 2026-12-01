# Plataforma completa en tu máquina: kind + registry local + Flux + monitoreo + API.
# Requiere Docker, kind, kubectl, helm, flux, sops y age.
TAG ?= local
REGISTRY ?= localhost:5001
.PHONY: cluster imagen desplegar caos grafana destruir todo

cluster: ## Clúster kind con un registry local enganchado (kind-registry:5000 adentro, localhost:5001 afuera)
	bash scripts/kind-local.sh

imagen:
	docker build -t $(REGISTRY)/api:$(TAG) app
	docker push $(REGISTRY)/api:$(TAG)

desplegar: imagen
	flux install --timeout=5m
	kubectl create namespace dev --dry-run=client -o yaml | kubectl apply -f -
	bash scripts/cifrar-secreto.sh
	kubectl -n flux-system create configmap version-app --from-literal=IMAGE_TAG=$(TAG) --dry-run=client -o yaml | kubectl apply -f -
	helm package charts/api -d /tmp/chart && helm push /tmp/chart/api-*.tgz oci://$(REGISTRY)/charts --plain-http
	flux push artifact oci://$(REGISTRY)/plataforma:actual --path=. --insecure-registry --source=local --revision=local@sha1:$$(git rev-parse HEAD)
	kubectl apply -f clusters/kind/plataforma.yaml
	kubectl -n flux-system wait kustomization/apps --for=condition=ready --timeout=15m

caos: ## Rompe la API y comprueba que se dispara la alerta (necesita API_TOKEN del secreto)
	API_TOKEN=$$(kubectl -n dev get secret api-token -o jsonpath='{.data.API_TOKEN}' | base64 -d) bash scripts/prueba-caos.sh

grafana: ## Grafana en http://localhost:3000 (usuario admin)
	kubectl -n monitoreo port-forward svc/grafana 3000:80

destruir:
	kind delete cluster --name plataforma; docker rm -f kind-registry

todo: cluster desplegar caos
