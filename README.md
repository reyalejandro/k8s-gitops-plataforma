# k8s-gitops-plataforma

[![Plataforma](https://github.com/reyalejandro/k8s-gitops-plataforma/actions/workflows/plataforma.yml/badge.svg)](https://github.com/reyalejandro/k8s-gitops-plataforma/actions/workflows/plataforma.yml)
[![Página](https://github.com/reyalejandro/k8s-gitops-plataforma/actions/workflows/pages.yml/badge.svg)](https://reyalejandro.github.io/k8s-gitops-plataforma/)

> **English summary.** A small but complete Kubernetes platform that is rebuilt from scratch on every push, inside
> GitHub Actions. A Python API is tested, built into a container image, scanned with Trivy, given an SBOM and signed
> keyless with cosign. The deploy job verifies that signature, creates a **kind** cluster with a local registry,
> installs **Flux**, ships the configuration and the Helm chart as **OCI artifacts**, decrypts a **SOPS + age**
> secret, and lets Flux install **kube-prometheus-stack 94.4.0** and the API. It ends with a **chaos test**: the API
> is told to fail 50 % of requests and the job only passes if Prometheus fires the `ApiErroresAltos` alert, which
> links to a runbook, and the alert resolves after the API is repaired. Project page (English), with the real output of
> the latest green deploy: https://reyalejandro.github.io/k8s-gitops-plataforma/
> The same signed image also runs as a **live demo on Google Cloud Run**
> (https://api-demo-216798624192.us-central1.run.app), deployed by digest from CI, after the chaos test passes, with
> keyless Workload Identity Federation.

Proyecto de portfolio. Autor: Alejandro Rey.

**Cómo se arma de 0 a 100** (requisitos, orden de los archivos, comandos y salidas esperadas):
[docs/paso-a-paso.md](docs/paso-a-paso.md).

## Qué resuelve

En muchos equipos «desplegar» significa que alguien corre `kubectl apply` desde su máquina, los secretos andan en
texto plano, nadie sabe si la imagen que corre es la que se probó y el monitoreo se configura a mano y nunca se
comprueba. Este repositorio muestra la alternativa, de punta a punta y **probada en cada commit**:

- **El clúster se describe en Git y lo aplica Flux** (GitOps): nadie toca el clúster a mano.
- **Sólo se despliega una imagen escaneada y firmada**, y la firma se verifica antes de desplegar.
- **El secreto viaja cifrado** (SOPS + age) y sólo el clúster tiene la clave para descifrarlo.
- **El monitoreo es código** (reglas, alertas con runbook y dashboard) y **se prueba rompiendo la app a propósito**.

## Cómo funciona

```mermaid
flowchart LR
  subgraph CI["GitHub Actions (cada push)"]
    A[calidad<br/>unittest · helm lint · kubeconform] --> B[imagen<br/>build · Trivy · SBOM · cosign sign]
    B --> C[despliegue<br/>cosign verify]
  end
  C --> K[kind + registry local]
  C -->|flux push artifact| R[(registry<br/>kind-registry:5000)]
  C -->|helm push| R
  R --> F[Flux<br/>OCIRepository]
  F --> I[Kustomization infra<br/>kube-prometheus-stack 94.4.0]
  I -->|dependsOn| P[Kustomization apps<br/>SOPS · HelmRelease api]
  P --> X[Prueba de caos<br/>50 % de errores]
  X --> AL{{ApiErroresAltos<br/>firing}}
  AL --> RB[runbook]
  X -->|sólo main de este repo| D[demo-cloud-run<br/>cosign verify · Artifact Registry · Cloud Run por digest]
```

### Paso a paso (lo que hace `.github/workflows/plataforma.yml`)

1. **calidad**: 9 pruebas de la API con `unittest` (salud, preparación, métricas, rutas desconocidas que no crean
   series nuevas, token del modo caos, sin token configurado, tasas inválidas y `/metrics` sin datos del proceso ni
   horas), `helm lint` del chart, validación con **kubeconform** (`-strict`, Kubernetes 1.33.0) del chart renderizado
   y de los manifiestos de `infra/`, `apps/` y `clusters/`, con los CRDs (`ServiceMonitor`, `PrometheusRule`, Flux)
   contra el catálogo de esquemas de datree fijado por commit, y **pruebas unitarias de las tres alertas con `promtool`**
   (`pruebas/alertas.yaml`): se le dan métricas inventadas a las reglas renderizadas del chart y se comprueba qué
   alertas se disparan con 50 % de errores, que ninguna se dispara con 1 % y que `ApiSinRespuesta` marca sólo el pod
   caído. kubeconform y promtool se bajan del release oficial y se verifican contra un sha256 fijado en el workflow.
   Las dependencias de Python se instalan con `--require-hashes`.
2. **imagen**: construye la imagen una sola vez, etiquetada con el SHA del commit, y la publica en GHCR. Corre las
   mismas pruebas de la API dentro de esa imagen (con su Python, no el del runner). Después **Trivy** la escanea y corta el pipeline si hay vulnerabilidades HIGH o CRITICAL con arreglo disponible: la imagen
   ya quedó en GHCR, pero sin firma, y el despliegue sólo acepta imágenes firmadas. Se genera un **SBOM** SPDX
   (queda como artefacto de la corrida) y se **firma** con cosign *keyless* (certificado de corta duración emitido
   para la identidad OIDC del workflow; no hay claves que guardar).
3. **despliegue**:
   - `cosign verify` con la identidad exacta del workflow (archivo y ref de la corrida: en `main` no acepta
     firmas de un PR ni de otra rama) y el emisor de GitHub: si la firma no coincide, no se despliega.
   - **kind** con un registry local (`kind-registry:5000`), Helm, la CLI de Flux, **age** y **SOPS** (bajado del
     release oficial y verificado contra un sha256 fijado en el workflow).
   - La imagen verificada (por digest) se copia al registry del clúster.
   - `make desplegar` (el mismo que en local, sin rehacer la imagen): `flux install`, y
     `scripts/cifrar-secreto.sh` genera un token al azar, lo cifra con SOPS + age en
     `apps/dev/secreto.sops.yaml` y carga la clave privada en el secreto `sops-age` del clúster. La clave vive sólo
     durante la corrida.
   - El chart se publica como artefacto OCI de Helm y **toda la configuración del repo** como artefacto OCI de Flux
     (`flux push artifact`), con el commit como revisión.
   - `clusters/kind/plataforma.yaml` crea el `OCIRepository` y dos `Kustomization`: `infra` (monitoreo) y `apps`
     (que depende de `infra`, descifra con SOPS y sustituye `${IMAGE_TAG}`). El job espera a que las dos estén
     `Ready` y a que el rollout de la API termine.
4. **Prueba de caos** (`scripts/prueba-caos.sh`): comprueba que Prometheus descubrió la API y que `ApiErroresAltos`
   está inactiva (control: una alerta que siempre suena no sirve), activa el modo caos (`POST /admin/caos?tasa=0.5`
   con el token del secreto), genera tráfico y espera hasta 6 minutos a que la alerta llegue a `firing`. Después
   repara la API y espera hasta 5 minutos a que la alerta se resuelva.
5. **Evidencia**: la salida del estado de Flux y el HPA y la de la prueba de caos se guardan como artefacto
   `evidencia` de la corrida (sólo existe si el despliegue y la prueba de caos pasaron). Cuando la corrida termina en
   `main`, `pages.yml` la publica en la [página del proyecto](https://reyalejandro.github.io/k8s-gitops-plataforma/)
   como `evidencia.json`, sin fechas ni horas (un paso del workflow lo comprueba): lo que se ve ahí es el log real del
   último despliegue verde, no una copia pegada a mano. Si el artefacto ya venció (90 días), se vuelve a publicar la
   evidencia que estaba.

### Qué hay en el repo

| Carpeta | Contenido |
|---|---|
| `app/` | API en Python (biblioteca estándar + `prometheus-client`), pruebas y `Dockerfile` multietapa sin root |
| `charts/api/` | Chart de Helm: Deployment endurecido, Service, HPA, PodDisruptionBudget, NetworkPolicy, ServiceMonitor y PrometheusRule con SLO |
| `infra/monitoreo/` | `HelmRepository` y `HelmRelease` de kube-prometheus-stack 94.4.0, dashboard de Grafana como `ConfigMap` |
| `apps/dev/` | Namespace con Pod Security `restricted`, `OCIRepository` del chart, `HelmRelease` de la API y el secreto cifrado (se genera, no se commitea) |
| `clusters/kind/` | Punto de entrada de Flux: de dónde lee y en qué orden aplica |
| `scripts/` | `kind-local.sh` (clúster local), `cifrar-secreto.sh` (SOPS + age), `prueba-caos.sh` |
| `pruebas/` | `alertas.yaml`: pruebas unitarias de las alertas con `promtool` |
| `site/` | Página del proyecto en GitHub Pages (en inglés); `pages.yml` le agrega la evidencia del CI |
| `Makefile` | `make todo` en local; el CI usa su `make desplegar` |
| `docs/runbooks/` | Un runbook por alerta: qué significa, cómo confirmar, cómo mitigar |
| `docs/paso-a-paso.md` | Cómo reconstruir el proyecto de 0 a 100 |

## Inicio rápido

**Opción 1, sin instalar nada:** hacé un fork y corré el workflow «Plataforma» desde la pestaña *Actions* de tu
fork (*Run workflow*). Es exactamente lo que se prueba en cada push, salvo la demo en Cloud Run, que en un fork se
saltea porque necesita el proyecto de Google Cloud de este repo. (Un pull request desde un fork hacia este repo corre
sólo el job `calidad`: GitHub no le da permiso para publicar ni firmar imágenes.)

**Opción 2, en tu máquina** (necesita Docker, kind, kubectl, helm, flux, sops, age, curl y jq):

```bash
git clone https://github.com/reyalejandro/k8s-gitops-plataforma && cd k8s-gitops-plataforma
make todo        # clúster kind + registry, imagen, Flux, monitoreo, API y prueba de caos
```

`make todo` se puede repetir: no recrea el clúster si ya existe, reusa el token y la etiqueta de la imagen es una
huella de `app/` (si editás la app, `make desplegar` construye y despliega la imagen nueva).

Después: `make grafana` (Grafana en http://localhost:3000, dashboard «API · tráfico, errores y SLO»; la contraseña
de `admin` está en el secreto `grafana` del namespace `monitoreo`) y `make destruir` para borrar todo.

Sólo las pruebas de la API, con Python 3 (en un entorno virtual, sin tocar el Python del sistema):

```bash
cd app && python3 -m venv .venv && .venv/bin/pip install -r requirements.txt && .venv/bin/python -m unittest -v
```

> Aclaración honesta: el CI corre `make desplegar`, pero crea el clúster con `helm/kind-action` y copia la imagen ya
> firmada en lugar de construirla: `make cluster` (`scripts/kind-local.sh`, receta oficial de kind para un registry
> local) y `make imagen` no se ejecutan en el CI.

## Demo en vivo en Cloud Run

La misma imagen escaneada y firmada corre en Google Cloud Run:
**https://api-demo-216798624192.us-central1.run.app** (la página del proyecto tiene botones `GET /` y `GET /metrics`).

- El job `demo-cloud-run` corre sólo en `main` de este repo, después de `despliegue` (firma verificada y prueba de
  caos en verde): vuelve a verificar la firma con cosign, copia la imagen de GHCR a Artifact Registry (`us-central1`,
  repositorio `portfolio`) sin cambiarla (`docker buildx imagetools create` conserva el digest) y la despliega por
  digest como el servicio `api-demo`. La URL la asigna Cloud Run al crear el servicio. Después comprueba que `/`
  responde la versión de este commit con el header CORS de la página y que `POST /admin/caos` responde 401.
- `demo.yml` repite una vez por día el chequeo de `/` (que responda una versión y el header CORS); si falla, GitHub
  notifica la corrida fallida. GitHub pausa los workflows programados de un repo público tras 60 días sin actividad.
- **Sin claves**: entra con Workload Identity Federation (pool `github`), cuyo proveedor sólo acepta tokens que
  cumplen `assertion.repository=='reyalejandro/k8s-gitops-plataforma' && assertion.ref=='refs/heads/main'`, como la
  cuenta `github-deploy`: `roles/run.admin` y `roles/artifactregistry.writer` a nivel proyecto, y
  `roles/iam.serviceAccountUser` sólo sobre la cuenta `api-runtime`, que le da `actAs` (sin eso no puede desplegar un
  servicio que corra como otra cuenta). La API corre con `api-runtime`, que no tiene roles.
- **Costo**: 1 instancia acota la CPU; los pedidos y los logs no; el presupuesto sólo avisa. Escala a cero sin
  tráfico (la primera llamada tarda unos segundos), región `us-central1` por precio de nivel 1 y un presupuesto de
  USD 1 con avisos al 50, 90 y 100 %, que no corta el gasto. En el peor caso, alguien que le pegue todo el mes la
  mantiene ocupada: unos USD 55-65 por mes de CPU, más pedidos, salida de datos y logs, sin techo.
- **Pública sólo para leer**: lo único que hace algo sin token es GET. `POST /admin/caos` responde 401 porque en
  Cloud Run no hay token. La API permite `fetch` desde `https://reyalejandro.github.io` (CORS).
- El chequeo del CI llama a `/` y no a `/healthz`: Cloud Run reserva algunas rutas puntuales, como `/healthz`, y
  responde su propio 404.

La configuración de Google Cloud (pool, cuentas y presupuesto) se hizo una vez fuera del repo; está descrita en el
[paso a paso](docs/paso-a-paso.md#12-la-demo-en-vivo-en-cloud-run).

## Decisiones

- **Flux con artefactos OCI en vez de leer GitHub.** El CI empaqueta el commit que está probando y Flux lo toma del
  registry del clúster. Así se despliega exactamente esa revisión (no «lo último de `main`»), el clúster no necesita
  credenciales de GitHub y el mismo mecanismo sirve para un repo privado. En producción, el `OCIRepository` apuntaría
  a un registry real y se verificaría la firma del artefacto.
- **kind** porque crea un clúster Kubernetes real dentro de Docker en un runner gratuito y se tira al terminar.
- **SOPS con una clave age efímera en el CI.** Cada corrida genera su clave y su token, cifra y carga la clave privada
  sólo en el clúster de prueba. No hay secretos guardados en GitHub y el archivo cifrado ni se commitea
  (`.gitignore`). En un equipo real, el `*.sops.yaml` sí se commitea y la clave age vive en un gestor de secretos.
- **HelmRelease con `chartRef` a un `OCIRepository`** (API v2 de Flux) en vez de un `HelmRepository`: el chart es un
  artefacto versionado más, igual que la imagen.
- **`infra` antes que `apps` (`dependsOn`)**: el `ServiceMonitor` y la `PrometheusRule` de la API necesitan las CRDs
  del operador de Prometheus.
- **Alerta con SLO de 99,9 %**: reglas de grabación con la proporción de errores en 1 min, 5 min y 1 h; una alerta
  rápida (`ApiErroresAltos`, > 5 % durante 1 min) y una de quema de presupuesto en dos ventanas (14,4 × el
  presupuesto en 1 h **y** en 5 min), la receta del libro de SRE de Google.
- **NetworkPolicy que kind no aplica.** El chart define entrada denegada por defecto (sólo el namespace propio y
  `monitoreo`), pero **kindnet, la red por defecto de kind, no implementa NetworkPolicy**: en este clúster la política
  existe pero no se hace cumplir. Para probarla haría falta un CNI como Calico o Cilium.
- **HPA sin metrics-server.** kind no trae metrics-server, así que el HPA no puede leer el CPU y **no escala por
  carga**. Pero sí aplica el mínimo: si el Deployment tiene menos réplicas que `minReplicas` (2), el controlador lo
  sube sin consultar métricas. El CI lo comprueba después del rollout (`kubectl wait` hasta 2 réplicas listas y
  `kubectl get hpa/api deploy/api`). En la evidencia de cada corrida (en la página) se ve `cpu: <unknown>/70%` en el
  HPA (no hay métricas) y `deployment.apps/api 2/2` (la columna REPLICAS del HPA puede mostrar todavía 1 porque su
  estado se actualiza en la siguiente sincronización). Con 2 pods, el `PodDisruptionBudget` con `minAvailable: 1` deja drenar un nodo
  de a uno. Ver «Qué mejoraría».
- **Imagen endurecida**: multietapa, sin pip/setuptools en la final, usuario 10001, raíz de sólo lectura,
  `capabilities: drop ALL`, `seccomp RuntimeDefault`, sin token de service account, y namespace con Pod Security
  `restricted` (rechaza pods que no cumplan).

## Herramientas y metodologías

### Herramientas

| Herramienta | Qué es | Qué hace en este proyecto | Para qué sirve |
|---|---|---|---|
| Kubernetes | Orquestador de contenedores | Corre la API, el monitoreo y los controladores de Flux | Desplegar, escalar y recuperar aplicaciones de forma declarativa |
| kind | Kubernetes dentro de contenedores Docker | Crea el clúster de prueba en el runner del CI (y en local con `make cluster`) | Tener un clúster real y descartable para CI o desarrollo |
| helm/kind-action | Acción de GitHub para kind | Crea el clúster `plataforma` con un registry local enganchado | Levantar kind en Actions en un paso |
| Registry de contenedores (registry:2) | Servidor de imágenes OCI | `kind-registry:5000` guarda la imagen, el chart y la configuración | Que el clúster descargue artefactos sin salir a internet |
| Flux | Herramienta GitOps de la CNCF | Lee la configuración del `OCIRepository` y aplica `infra` y `apps` con Kustomize y Helm | Que el clúster converja solo al estado declarado |
| kubectl | CLI oficial de Kubernetes | Crea el ConfigMap de la versión, aplica el punto de entrada de Flux, espera (`wait`, `rollout status`), hace `port-forward` en la prueba de caos y vuelca el diagnóstico | Operar y consultar cualquier clúster desde la terminal o un script |
| Kustomize | Composición de manifiestos YAML | Arma `infra/` y `apps/dev/`; Flux sustituye `${IMAGE_TAG}` | Reusar manifiestos sin plantillas |
| Helm | Gestor de paquetes de Kubernetes | Chart `charts/api` y chart de kube-prometheus-stack; `helm lint`, `helm package`, `helm push` OCI | Empaquetar y versionar aplicaciones de Kubernetes |
| kubeconform | Validador de manifiestos contra esquemas | Valida en modo estricto lo que renderiza el chart | Detectar YAML inválido antes de llegar al clúster |
| Docker / Buildx | Construcción de imágenes | Build multietapa de la API y copia de la imagen al registry de kind | Empaquetar la app con sus dependencias |
| GHCR | Registry de contenedores de GitHub | Guarda la imagen firmada, etiquetada con el SHA del commit | Distribuir imágenes junto al código |
| Trivy | Escáner de vulnerabilidades | Escanea la imagen ya publicada en GHCR y corta el pipeline con HIGH/CRITICAL que tengan arreglo, antes de firmarla | Que una imagen con fallas conocidas no se firme ni se despliegue |
| Syft (anchore/sbom-action) | Generador de SBOM | Produce el inventario SPDX de paquetes de la imagen | Saber qué hay adentro cuando aparece una CVE nueva |
| cosign (Sigstore) | Firma y verificación de artefactos | Firma keyless en `imagen` y `cosign verify` con identidad exacta (workflow y ref) en `despliegue` y en `demo-cloud-run` | Garantizar que lo que se despliega es lo que construyó este pipeline |
| SOPS | Cifrado de archivos de configuración | Cifra sólo `data` del Secret de Kubernetes; Flux lo descifra en el clúster | Guardar secretos en Git sin exponerlos |
| age | Herramienta de cifrado moderna y simple | Genera el par de claves efímero que usa SOPS | Claves pequeñas y fáciles de manejar |
| kube-prometheus-stack | Chart con Prometheus Operator, Prometheus, Alertmanager y Grafana | Monitoreo completo, versión fija 94.4.0 | Métricas, alertas y dashboards estándar en Kubernetes |
| Prometheus | Base de series de tiempo y motor de alertas | Raspa `/metrics` cada 15 s, evalúa reglas y dispara `ApiErroresAltos` | Detectar fallas por métricas |
| promtool | CLI de Prometheus | `promtool test rules` prueba las tres alertas con métricas inventadas | Probar alertas como se prueba código |
| Alertmanager | Enrutador de alertas | Recibe las alertas de Prometheus (sin destino configurado en este repo) | Avisar a la persona de guardia |
| Grafana | Visualización | Dashboard como código: tráfico por código, errores 1m/1h, latencia p95, disponibilidad vs SLO | Ver el estado del servicio de un vistazo |
| Python + prometheus-client | Lenguaje y biblioteca de métricas | API con `/healthz`, `/readyz`, `/metrics` y modo caos | App de ejemplo instrumentada |
| unittest | Framework de pruebas de la biblioteca estándar | 9 pruebas HTTP contra el servidor real, en el runner y dentro de la imagen | Probar la API sin dependencias extra |
| GitHub Actions | CI/CD de GitHub | `calidad` → `imagen` → `despliegue`, `demo-cloud-run` (sólo en `main`) y la publicación de la página | Automatizar todo en cada push |
| Cloud Run | Servicio de Google Cloud que corre contenedores sin administrar servidores | Sirve la demo en vivo `api-demo` (`gcloud run deploy`), con máximo 1 instancia y escala a cero | Exponer la API real a quien visite la página, pagando sólo cuando se usa |
| Artifact Registry | Registry de imágenes de Google Cloud | Repositorio `portfolio` en `us-central1` donde el CI copia la imagen firmada | Que Cloud Run descargue la imagen desde Google |
| Workload Identity Federation | Federación de identidades de Google Cloud | Cambia el token OIDC del workflow por credenciales de `github-deploy`, sólo para este repo en `main` | Desplegar en Google Cloud sin claves guardadas en GitHub |
| google-github-actions/auth | Acción oficial de Google para GitHub Actions | Hace el login con Workload Identity Federation en el job `demo-cloud-run` | Autenticarse en un paso, sin claves |
| GitHub Pages | Hosting estático de GitHub | Publica `site/` con `pages.yml`, más la evidencia de la última corrida verde | Documentación pública del proyecto |
| Make | Automatizador de tareas | `make todo`, `make caos`, `make grafana`, `make destruir`; el CI corre `make desplegar` | Un comando para reproducir todo en local |
| jq / curl | Utilidades de JSON y HTTP | La prueba de caos consulta la API de Prometheus y la de la app | Scripts de verificación simples |
| Mermaid | Diagramas como texto | Diagrama de arquitectura de este README | Documentación que vive con el código |

### Metodologías y prácticas

| Metodología / práctica | Cómo se aplica en este repo |
|---|---|
| GitOps | El estado del clúster está en el repo; Flux lo reconcilia desde un artefacto OCI y nadie aplica cambios a mano |
| Infraestructura como código | Clúster, monitoreo, alertas, dashboard y app son archivos versionados |
| CI/CD | Cada push prueba, construye, escanea, firma, despliega y verifica |
| DevSecOps / shift-left | Trivy, SBOM, firma y verificación, secreto cifrado y Pod Security `restricted` dentro del pipeline, no después |
| Seguridad de la cadena de suministro (SLSA, Sigstore) | Imagen inmutable por digest, imágenes base fijadas por digest, acciones fijadas por SHA, herramientas con versión fija y checksum, `provenance: true`, firma keyless y verificación de identidad antes del deploy |
| Mínimo privilegio | `permissions` por job en el workflow, contenedor sin root ni capacidades, sin token de service account |
| SRE / SLO y presupuesto de errores | SLO de 99,9 %, reglas de grabación y alerta de quema rápida en dos ventanas |
| Observabilidad como código | ServiceMonitor, PrometheusRule y dashboard dentro del chart y del repo |
| Ingeniería del caos | El pipeline inyecta 50 % de errores y sólo pasa si la alerta estaba inactiva, se dispara y se resuelve al reparar |
| Runbooks | Cada alerta lleva `runbook_url` a `docs/runbooks/` |
| Postmortem sin culpables | Los runbooks cierran pidiendo causa raíz, una prueba que la cubra y un postmortem sin culpables |
| Artefacto inmutable («build once, deploy many») | La imagen se construye una vez, se etiqueta con el commit y se despliega por digest |
| Pruebas automatizadas como compuerta | Las 9 pruebas de la API, `helm lint`, kubeconform y las pruebas de alertas con promtool corren en `calidad` y, si fallan, no se construye la imagen (no es TDD: las pruebas no se escribieron antes del código) |
| 12-factor | Configuración por variables de entorno (`API_TOKEN`, `APP_VERSION`, `PORT`), logs a stdout, apagado ordenado con SIGTERM |

## Qué salió mal y cómo lo resolví

1. **El workflow no arrancaba (0 s).** Un nombre de paso tenía dos puntos («...sin claves: certificado...») y YAML lo
   interpretaba como un mapa. Se resolvió poniendo el nombre entre comillas (`835deab`).
2. **Trivy frenó la imagen.** La imagen base traía `pip` y `setuptools`, y sus dependencias internas (urllib3,
   msgpack) tenían vulnerabilidades HIGH con arreglo. Como en ejecución no se instala nada, la imagen final los
   desinstala, aplica los parches del sistema y las dependencias se copian desde otra etapa (`ea1b950`).
3. **El checksum de SOPS fallaba** («No such file or directory»): bajaba el binario con otro nombre y `sha256sum -c`
   busca el nombre que figura en `checksums.txt`. Ahora se baja con su nombre original (`curl -O`, `8c1163b`).
4. **El paso de kind se colgó** en una corrida; se canceló y se relanzó sin cambios.
5. **El cifrado del secreto fallaba sin mensaje.** `mktemp` creaba el archivo y `age-keygen -o` se niega a pisar uno
   existente, pero el error se tiraba a `/dev/null`. Ahora la clave se escribe en un directorio temporal nuevo y los
   errores se ven (`c9adb17`). Con eso la corrida 46747995363 quedó en verde.
6. **Documenté mal el HPA.** Había escrito que sin metrics-server corría un solo pod, basándome en una línea del log
   de la prueba de caos que sólo cuenta los pods que Prometheus ya raspó en ese momento. Una revisión lo marcó: el
   HPA lleva el Deployment a `minReplicas` sin métricas. Ahora el CI comprueba las 2 réplicas y el script dice
   exactamente lo que mide (`c62fc3e`).
7. **La primera demo en Cloud Run falló al comprobarse.** El despliegue terminó bien, pero el `curl` a `/healthz` dio
   404 de Google: Cloud Run reserva algunas rutas puntuales, como `/healthz` (`/readyz` sí responde). Ahora el CI
   comprueba `/` (`1bac41a`).

## Qué mejoraría

- Instalar **metrics-server** en `infra` para que el HPA escale por CPU, y probar el escalado con carga.
- Escanear con Trivy **antes** de publicar en GHCR (build local, escaneo y recién después push), para que una imagen
  vulnerable ni siquiera llegue al registry.
- Usar **Calico o Cilium** en kind para que la NetworkPolicy se haga cumplir, y agregar una prueba que demuestre que
  un pod de otro namespace no puede entrar.
- Firmar también los artefactos OCI de configuración y del chart, y que Flux los **verifique** (`spec.verify`).
- Configurar un receptor real en Alertmanager (Slack o correo) y probar que la notificación llega.
- Una política de admisión (Kyverno) que sólo acepte imágenes firmadas por este workflow.
- Separar entornos (`dev`, `prod`) con overlays de Kustomize y promoción por PR.
- Una **política de limpieza en Artifact Registry**: cada commit en `main` copia una imagen nueva (etiquetada con su
  SHA) al repositorio `portfolio` y hoy nada borra las viejas.
- Una **condición de Workload Identity Federation más estricta**: además de `repository` y `ref`, exigir
  `repository_id` (no cambia si el repo se renombra o otro toma el nombre) y `job_workflow_ref` de
  `.github/workflows/plataforma.yml`, para que sólo ese workflow pueda entrar como `github-deploy`.
