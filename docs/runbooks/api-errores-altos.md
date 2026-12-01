# Runbook: ApiErroresAltos

**Qué significa.** Más del 5 % de los pedidos a la API devuelve un error 5xx durante al menos un minuto.
**Impacto.** Usuarios reciben errores. Si sigue, consume el presupuesto de errores del SLO (99,9 %).

## 1. Confirmar y medir el alcance (2 min)

```bash
kubectl -n dev get pods -l app.kubernetes.io/name=api          # ¿todos Running y Ready?
kubectl -n dev logs -l app.kubernetes.io/name=api --tail=50     # ¿qué error devuelven?
```

En Grafana, dashboard «API · tráfico, errores y SLO»: ¿todos los códigos o sólo `/`? ¿desde cuándo?

## 2. ¿Qué cambió? (casi siempre es un deploy)

```bash
flux get helmreleases -n dev                 # versión y última reconciliación
helm history api -n dev                      # revisiones del release
kubectl -n flux-system get configmap version-app -o jsonpath='{.data.IMAGE_TAG}'
```

## 3. Mitigar primero

- **Si coincide con un deploy:** volver a la versión anterior por Git (revertir el commit que cambió la imagen); Flux reconcilia solo. Urgente: `helm rollback api <revisión> -n dev` y después llevarlo a Git.
- **Si es el modo caos activado** (prueba): `POST /admin/caos?tasa=0` con el token.
- **Si es un pod con problemas:** `kubectl -n dev delete pod <pod>`; el Deployment crea otro.

## 4. Después

Causa raíz, una prueba que la cubra y un postmortem sin culpables en `docs/postmortems/`.
