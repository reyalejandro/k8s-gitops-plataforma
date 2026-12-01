# Runbook: ApiPresupuestoDeErroresQuemandoseRapido

**Qué significa.** Los errores consumen el presupuesto del SLO 14,4 veces más rápido de lo sostenible, en la ventana de 1 hora y también en la de 5 minutos. A ese ritmo, el presupuesto de 30 días se agota en unos 2 días.
**Por qué dos ventanas.** La de 1 h evita alertar por un pico de segundos; la de 5 min hace que la alerta se apague apenas se arregla.

## Qué hacer

1. Seguir el [runbook de errores altos](api-errores-altos.md): es la misma causa vista desde el SLO.
2. Congelar despliegues que no sean la corrección hasta que la proporción de errores baje.
3. Calcular cuánto presupuesto quedó: panel «Disponibilidad (1h) vs SLO» y `1 - api:errores:ratio_1h`.
