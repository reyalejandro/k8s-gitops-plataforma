# Runbook: ApiSinRespuesta

**Qué significa.** Prometheus no puede leer `/metrics` de al menos un pod de la API durante un minuto.

## Qué revisar

```bash
kubectl -n dev get pods -l app.kubernetes.io/name=api -o wide
kubectl -n dev describe pod <pod>              # Events: OOMKilled, probes fallando, imagen inexistente
kubectl -n dev logs <pod> --previous           # logs del contenedor que se cayó
kubectl -n dev get endpoints api               # ¿el Service tiene pods listos detrás?
```

- **CrashLoopBackOff:** ver `--previous`; si es memoria, revisar `resources` en `charts/api/values.yaml`.
- **ImagePullBackOff:** la etiqueta de `version-app` no existe en el registry.
- **Pods sanos pero sin métricas:** revisar el ServiceMonitor y la NetworkPolicy (Prometheus tiene que poder entrar desde `monitoreo`).
