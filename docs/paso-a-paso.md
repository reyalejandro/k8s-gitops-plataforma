# Paso a paso: cómo se arma este proyecto de 0 a 100

Guía para reconstruir el repositorio desde cero sin contexto previo. Explica qué instalar, en qué orden se crea cada
archivo y por qué, qué comando se corre en cada paso, qué salida esperar y cómo se prueba.

> Sobre el orden. El primer commit (`9275b82`) trajo la plataforma entera de una vez (app, chart, Flux, monitoreo,
> scripts y CI). El orden de abajo no es el de los commits, sino el de las dependencias: cada capa usa la anterior.
> Los commits que vinieron después (runbooks, `Makefile`, arreglos, página y demo en Cloud Run) se marcan en cada
> paso con su hash, y los errores que aparecieron en el camino están al final.

## 0. Requisitos

Los scripts y el `Makefile` son bash: en Windows, usar WSL2.

| Herramienta | Para qué | Dónde se usa |
|---|---|---|
| Git y una cuenta de GitHub | Versionar, y usar Actions, GHCR y Pages | Todo el proyecto |
| Python 3 | Correr la API y sus pruebas | Pasos 1 y 2 |
| Docker | Construir la imagen; kind corre los nodos como contenedores | Pasos 2 y 9 |
| kind | Clúster Kubernetes dentro de Docker | Pasos 8 y 9 |
| kubectl | Operar el clúster | Pasos 8 a 10 |
| Helm (el CI usa v4.3.2) | Validar y empaquetar el chart | Pasos 3 y 9 |
| Flux CLI (el CI usa 2.10.1) | Instalar Flux y publicar la configuración como artefacto OCI | Paso 9 |
| SOPS (v3.13.3) y age | Cifrar el secreto de la API | Paso 8 |
| curl y jq | La prueba de caos consulta la API y Prometheus | Paso 8 |
| make | Un comando para todo | Paso 9 |
| kubeconform (v0.6.7), promtool (Prometheus v3.16.0) y yq | Validar manifiestos y probar alertas (el CI los baja solo) | Pasos 3 y 4 |
| Un proyecto de Google Cloud con facturación | Sólo para la demo en vivo | Paso 12 |

## 1. La API (`app/servidor.py`, `app/requirements.txt`, `app/test_servidor.py`)

Va primero porque todo lo demás existe para desplegarla y vigilarla. Es Python con la biblioteca estándar más
`prometheus-client` (única dependencia, versión fija 0.26.0):

- `GET /` saluda con la versión, o devuelve 500 según la tasa de error del modo caos.
- `GET /healthz` (vivo), `GET /readyz` (listo para tráfico) y `GET /metrics` (formato Prometheus).
- `POST /admin/caos?tasa=0.5` activa errores simulados; exige `Authorization: Bearer <API_TOKEN>`, comparado en
  tiempo constante. Sin token configurado, responde siempre 401.
- Configuración por variables de entorno (`API_TOKEN`, `APP_VERSION`, `PORT`) y apagado ordenado con SIGTERM.

```bash
cd app && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt && .venv/bin/python -m unittest -v
```

Salida esperada: las 9 pruebas en `ok` y al final `Ran 9 tests` y `OK`. Más tarde (`1db381d`) se agregaron dos
arreglos con su prueba: las rutas desconocidas comparten la etiqueta `otra` en las métricas (si no, cada path
inventado crearía una serie nueva) y el token se compara en tiempo constante. Después (`b4c03f8`) llegaron dos
pruebas más: sin `API_TOKEN` configurado, `Bearer ` vacío no pasa, y `/metrics` (público en la demo) muestra sólo
las métricas de la app, sin datos del proceso ni series `*_created`, que traen una hora. `requirements.txt` lleva
los hashes del paquete y se instala con `--require-hashes`.

## 2. La imagen (`app/Dockerfile`)

Multietapa: una etapa instala las dependencias y la final sólo copia lo necesario, aplica los parches del sistema,
desinstala pip y setuptools, y corre como el usuario 10001. La imagen base está fijada por digest.

```bash
docker build -t api:local app
docker run --rm -p 8080:8080 api:local
curl http://localhost:8080/      # {"mensaje": "hola desde la plataforma", "version": "dev"}
```

## 3. El chart de Helm (`charts/api/`)

Empaqueta la API para Kubernetes. `values.yaml` tiene los valores que cambian (imagen, puerto, recursos, réplicas,
SLO); las plantillas:

- `deployment.yaml`: sin root, raíz de sólo lectura, `capabilities: drop ALL`, `seccomp RuntimeDefault`, sin token
  de service account, sondas en `/readyz` y `/healthz`, y el token leído del secreto `api-token`.
- `service.yaml`, y `disponibilidad.yaml` con el HPA (2 a 5 réplicas), el PodDisruptionBudget y la NetworkPolicy.
- `monitoreo.yaml`: el `ServiceMonitor` (Prometheus raspa `/metrics`) y la `PrometheusRule` con reglas de grabación
  de errores en 1 min, 5 min y 1 h, y tres alertas (`ApiErroresAltos`, `ApiPresupuestoDeErroresQuemandoseRapido` y
  `ApiSinRespuesta`), cada una con su `runbook_url`.

```bash
helm lint charts/api
helm template api charts/api --namespace dev | kubeconform -strict -summary -ignore-missing-schemas -kubernetes-version 1.33.0
```

Salida esperada: helm lint sin errores (`0 chart(s) failed`) y en el resumen de kubeconform `Invalid: 0, Errors: 0`. El
`ServiceMonitor` y la `PrometheusRule` figuran como salteados: son CRDs sin esquema en kubeconform.

## 4. Las pruebas de las alertas (`pruebas/alertas.yaml`)

Se agregaron más tarde (`894bca0`). Le dan a las reglas métricas inventadas y comprueban qué alertas se disparan con
50 % de errores, que ninguna se dispara con 1 % y que `ApiSinRespuesta` marca sólo el pod caído. Las reglas salen
del chart renderizado, así se prueba exactamente lo que se despliega:

```bash
helm template api charts/api --namespace dev | yq 'select(.kind == "PrometheusRule") | .spec' > pruebas/reglas.yaml
promtool test rules pruebas/alertas.yaml     # SUCCESS
```

## 5. Los runbooks (`docs/runbooks/`)

Se agregaron en el segundo commit (`835deab`). Uno por alerta: qué significa, cómo confirmar, cómo mitigar, y cierra
pidiendo un postmortem sin culpables. La `runbook_url` de cada alerta apunta acá.

## 6. El monitoreo como configuración de Flux (`infra/`)

`infra/monitoreo/` tiene el namespace `monitoreo`, el `HelmRepository` de prometheus-community, el `HelmRelease` de
kube-prometheus-stack con la versión fija 94.4.0 (apaga lo que kind no expone, como etcd y el scheduler, para no
tener alertas falsas, y lee `ServiceMonitor` y `PrometheusRule` de cualquier namespace) y el dashboard de Grafana
como `ConfigMap`. `infra/kustomization.yaml` los junta.

## 7. La app como configuración de Flux (`apps/dev/`)

- `namespace.yaml`: namespace `dev` con Pod Security `restricted` (rechaza pods que no cumplan).
- `chart.yaml`: un `OCIRepository` que lee el chart publicado en el registry del clúster.
- `api.yaml`: el `HelmRelease` de la API, con vuelta atrás automática si un upgrade falla y la etiqueta de la imagen
  como `${IMAGE_TAG}`, que Flux completa desde el ConfigMap `version-app`.
- `secreto.sops.yaml`: el secreto cifrado. No se escribe a mano ni se commitea (está en `.gitignore`): lo genera
  `scripts/cifrar-secreto.sh`.

## 8. El punto de entrada y los scripts

`clusters/kind/plataforma.yaml` le dice a Flux de dónde leer y en qué orden: un `OCIRepository` con toda la
configuración del repo, la `Kustomization` `infra` y la `Kustomization` `apps`, que depende de `infra` (el
`ServiceMonitor` necesita las CRDs del monitoreo), descifra con SOPS usando el secreto `sops-age` y sustituye
`${IMAGE_TAG}`.

Los scripts (`scripts/`):

- `kind-local.sh` (`835deab`): receta oficial de kind con registry local. Imprime
  `Clúster listo. Registry: localhost:5001 (afuera) y kind-registry:5000 (adentro).`
- `cifrar-secreto.sh`: genera una clave age nueva, crea un token al azar (o reusa el que ya tiene el clúster), lo
  cifra con SOPS en `apps/dev/secreto.sops.yaml` y carga la clave privada en el secreto `sops-age`. Imprime
  `Secreto cifrado en apps/dev/secreto.sops.yaml (clave pública age1...)`.
- `prueba-caos.sh`: comprueba que Prometheus raspa la API y que `ApiErroresAltos` está inactiva, activa 50 % de
  errores, genera tráfico y espera hasta 6 minutos a que la alerta llegue a `firing`; después repara la API y espera
  hasta 5 minutos a que se resuelva. La versión que exige el control antes y la resolución después es de `030309e`.

## 9. Todo junto en tu máquina (`Makefile`)

El `Makefile` llegó en `835deab` y se hizo repetible en `030309e`. `make todo` corre `cluster`, `desplegar` y `caos`:

```bash
make todo
```

Qué hace `make desplegar`, en orden: construye y sube la imagen al registry local (la etiqueta es una huella de
`app/`), `flux install`, `scripts/cifrar-secreto.sh`, crea el ConfigMap `version-app`, publica el chart con
`helm push` y toda la configuración con `flux push artifact`, aplica `clusters/kind/plataforma.yaml` y espera a que
`infra` y `apps` estén listas y a que termine el rollout de la API.

Salida esperada: los `kubectl wait` responden `condition met`, el rollout termina con `successfully rolled out` y la
prueba de caos termina con
`Prueba de caos OK: la alerta estaba inactiva, se disparó con la falla (con su runbook) y se resolvió al repararla.`
En el medio se ve la alerta pasar de `inactiva` a `pending`, después a `firing` y de vuelta a `inactiva`.

Después: `make grafana` (http://localhost:3000, usuario `admin`; la contraseña está en el secreto `grafana` del
namespace `monitoreo`) y `make destruir` para borrar el clúster y el registry.

## 10. El CI (`.github/workflows/plataforma.yml`)

Corre en cada push a `main` que no sea sólo documentación, en los pull requests y a mano. No hace falta configurar
secretos: usa el token del propio workflow. Jobs:

1. `calidad`: los pasos 1, 3 y 4 (pruebas de la API, `helm lint`, kubeconform y promtool, estos dos bajados del
   release oficial y verificados contra un sha256 fijado en el workflow). kubeconform valida el chart renderizado y
   los manifiestos de `infra/`, `apps/` y `clusters/`, con los CRDs contra el catálogo de esquemas de datree.
2. `imagen`: construye una sola vez con la etiqueta del commit, publica en GHCR, corre las pruebas de la API dentro
   de la imagen, Trivy la escanea y corta con
   HIGH/CRITICAL que tengan arreglo, genera el SBOM y la firma con cosign sin claves. Un pull request desde un fork
   corre sólo `calidad`.
3. `despliegue`: `cosign verify` con la identidad exacta del workflow, kind con registry (`helm/kind-action`), Helm,
   Flux, age y SOPS con su sha256, copia la imagen verificada al registry del clúster y corre el mismo
   `make desplegar` que en local (sin rehacer la imagen). Comprueba que el HPA lleva la API a 2 réplicas (`c62fc3e`),
   corre la prueba de caos y guarda la salida como artefacto `evidencia`.
4. `demo-cloud-run` (más tarde, `15b2af8`): ver el paso 12. Sólo corre en `main` de este repo.

Cómo se prueba: la pestaña *Actions* tiene que mostrar los cuatro jobs en verde. En un fork, *Run workflow* desde
*Actions*: `demo-cloud-run` aparece salteado, porque necesita el proyecto de Google Cloud del paso 12.

## 11. La página (`site/index.html` y `.github/workflows/pages.yml`)

Llegó en `5674f38` y la evidencia real en `805f8f2`. Una sola vez: *Settings* → *Pages* → *Source*: *GitHub
Actions*. `pages.yml` corre cuando cambia `site/` y cada vez que «Plataforma» termina en `main`: baja el artefacto
`evidencia` de la corrida más nueva que lo tenga (sólo existe si `despliegue` pasó, aunque falle la demo en Cloud
Run), arma `site/evidencia.json` y publica. Si el artefacto ya venció (90 días), vuelve a publicar la evidencia que
estaba en la página. La evidencia no lleva fechas ni horas: la prueba de caos imprime el tiempo transcurrido
(`+10 s`) y un paso de `pages.yml` falla si encuentra una fecha o una hora en `evidencia.json`.

Cómo se prueba: la página responde 200 y muestra el número de corrida y el log.

## 12. La demo en vivo en Cloud Run

Más tarde (`15b2af8` y `1bac41a`) se agregó una demo pública: la misma imagen escaneada y firmada corre en Cloud Run
en https://api-demo-216798624192.us-central1.run.app. Esa URL la asigna Cloud Run al crear el servicio (nombre del
servicio, número del proyecto y región) y `gcloud run deploy` la imprime como `Service URL`.

Configuración en Google Cloud, hecha una vez fuera del repo (el repo no la automatiza):

- Artifact Registry: repositorio Docker `portfolio` en `us-central1`. La región es `us-central1` por precio (nivel 1).
- Workload Identity Federation: pool `github` con un proveedor OIDC para GitHub que sólo acepta tokens del repo
  `reyalejandro/k8s-gitops-plataforma` en `refs/heads/main`. Así el CI entra sin claves guardadas.
- Cuenta de servicio `github-deploy` (la que usa el CI): `run.admin` y `artifactregistry.writer`. Si al recrearlo
  `gcloud run deploy` falla por `iam.serviceAccounts.actAs`, esa cuenta necesita además poder actuar como la cuenta
  de ejecución (`roles/iam.serviceAccountUser` sobre `api-runtime`).
- Cuenta de servicio `api-runtime`, con la que corre la API: sin permisos.
- Presupuesto de USD 1 con avisos al 50, 90 y 100 %. Un presupuesto avisa; no corta el gasto.

Costo: 1 instancia acota la CPU; los pedidos y los logs no; el presupuesto sólo avisa. En el peor caso, alguien que
le pegue todo el mes mantiene la instancia ocupada: unos USD 55-65 por mes de CPU, más pedidos, salida de datos y
logs, sin techo.

El job `demo-cloud-run` corre sólo en `main` de este repo, después de `despliegue` (firma verificada y prueba de caos
en verde):

1. `cosign verify` de la imagen de GHCR con la identidad exacta del workflow.
2. `google-github-actions/auth` cambia el token OIDC del workflow por credenciales de `github-deploy`, y
   `setup-gcloud` instala gcloud con versión fija.
3. Copia la imagen a Artifact Registry sin cambiarla: `docker buildx imagetools create` conserva el digest.
4. `gcloud run deploy api-demo` por digest, con `api-runtime`, mínimo 0 instancias (escala a cero), máximo 1,
   concurrencia 20, `APP_VERSION` con el commit corto y acceso público.
5. Comprueba que `/` responde la versión de este commit con el header CORS de la página y que `POST /admin/caos`
   responde 401, y deja la URL en el resumen de la corrida.

Es pública, pero lo único que hace algo sin token es GET: `POST /admin/caos` responde 401 porque en Cloud Run no hay
`API_TOKEN`. Para que la página (otro origen) pueda llamarla con `fetch`, la API responde con
`Access-Control-Allow-Origin: https://reyalejandro.github.io`. La página tiene dos botones, `GET /` y `GET /metrics`.

Cómo se prueba:

```bash
curl https://api-demo-216798624192.us-central1.run.app/          # {"mensaje": "hola desde la plataforma", "version": "<commit>"}
curl -X POST -H 'Content-Length: 0' 'https://api-demo-216798624192.us-central1.run.app/admin/caos?tasa=1'   # 401
```

La primera llamada puede tardar unos segundos: si no hubo tráfico, el servicio está apagado y arranca.

## 13. Lo que salió mal en el camino

1. **El workflow no arrancaba (0 s).** Un nombre de paso tenía dos puntos y YAML lo leía como un mapa. Se resolvió
   con comillas (`835deab`).
2. **Trivy frenó la imagen.** pip y setuptools de la imagen base traían urllib3 y msgpack con vulnerabilidades HIGH
   con arreglo. La imagen final los desinstala y aplica los parches del sistema (`ea1b950`).
3. **El checksum de SOPS fallaba.** El binario se bajaba con otro nombre y `sha256sum -c` busca el de
   `checksums.txt`. Ahora se baja con su nombre original (`8c1163b`).
4. **El paso de kind se colgó** en una corrida; se canceló y se relanzó sin cambios.
5. **El cifrado del secreto fallaba sin mensaje.** `age-keygen -o` no pisa un archivo existente y `mktemp` ya lo había
   creado; el error iba a `/dev/null`. Ahora la clave va a un directorio temporal nuevo y los errores se ven
   (`c9adb17`).
6. **El HPA estaba mal documentado.** Decía que corría un solo pod, leyendo una línea que sólo cuenta los pods que
   Prometheus ya raspó. El HPA lleva el Deployment a 2 réplicas aun sin métricas, y ahora el CI lo comprueba
   (`c62fc3e`).
7. **La primera demo en Cloud Run falló al comprobarse.** El despliegue terminó bien, pero `curl` a `/healthz` dio 404
   de Google: Cloud Run reserva algunas rutas puntuales, como `/healthz`. El chequeo pasó a `/` (`1bac41a`).
