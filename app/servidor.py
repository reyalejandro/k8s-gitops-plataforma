"""API mínima para la plataforma: salud, preparación, métricas de Prometheus y un modo caos.

- GET  /            responde un saludo (o un 500, según la tasa de error del modo caos)
- GET  /healthz     liveness: el proceso está vivo
- GET  /readyz      readiness: puede recibir tráfico
- GET  /metrics     métricas en formato Prometheus
- POST /admin/caos?tasa=0.5   activa errores simulados (requiere el token del secreto, cifrado con SOPS)
"""
import hmac
import json
import os
import random
import signal
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from prometheus_client import (CONTENT_TYPE_LATEST, GC_COLLECTOR, PLATFORM_COLLECTOR, PROCESS_COLLECTOR, REGISTRY,
                               Counter, Histogram, disable_created_metrics, generate_latest)

# /metrics es público en la demo: sólo las métricas de la app, sin datos del proceso ni series *_created (una hora)
disable_created_metrics()
for colector in (GC_COLLECTOR, PLATFORM_COLLECTOR, PROCESS_COLLECTOR):
    REGISTRY.unregister(colector)

PEDIDOS = Counter("http_requests_total", "Pedidos HTTP atendidos", ["ruta", "codigo"])
LATENCIA = Histogram("http_request_duration_seconds", "Duración de los pedidos", ["ruta"])

estado = {"tasa_error": 0.0, "listo": True}
TOKEN = os.environ.get("API_TOKEN", "")
VERSION = os.environ.get("APP_VERSION", "dev")


class Manejador(BaseHTTPRequestHandler):
    server_version = "api-plataforma"

    def _responder(self, codigo, cuerpo, tipo="application/json"):
        datos = cuerpo if isinstance(cuerpo, bytes) else json.dumps(cuerpo).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(datos)))
        # La página del proyecto (otro origen) llama a la demo en vivo de Cloud Run con fetch
        self.send_header("Access-Control-Allow-Origin", "https://reyalejandro.github.io")
        self.end_headers()
        self.wfile.write(datos)

    def do_GET(self):  # noqa: N802 (nombre impuesto por http.server)
        ruta = urlparse(self.path).path
        if ruta == "/metrics":
            return self._responder(200, generate_latest(), CONTENT_TYPE_LATEST)
        inicio = time.perf_counter()
        if ruta == "/healthz":
            codigo, cuerpo = 200, {"estado": "vivo"}
        elif ruta == "/readyz":
            codigo, cuerpo = (200, {"estado": "listo"}) if estado["listo"] else (503, {"estado": "no listo"})
        elif ruta == "/":
            if random.random() < estado["tasa_error"]:
                codigo, cuerpo = 500, {"error": "falla simulada (modo caos)"}
            else:
                codigo, cuerpo = 200, {"mensaje": "hola desde la plataforma", "version": VERSION}
        else:  # rutas desconocidas comparten etiqueta: un path por serie haría crecer la memoria sin límite
            codigo, cuerpo, ruta = 404, {"error": "no existe"}, "otra"
        LATENCIA.labels(ruta).observe(time.perf_counter() - inicio)
        PEDIDOS.labels(ruta, str(codigo)).inc()
        self._responder(codigo, cuerpo)

    def do_POST(self):  # noqa: N802
        url = urlparse(self.path)
        if url.path != "/admin/caos":
            return self._responder(404, {"error": "no existe"})
        recibido = self.headers.get("Authorization", "").encode()
        if not TOKEN or not hmac.compare_digest(recibido, f"Bearer {TOKEN}".encode()):  # tiempo constante
            return self._responder(401, {"error": "token inválido"})
        try:
            tasa = float(parse_qs(url.query).get("tasa", ["0"])[0])
        except ValueError:
            return self._responder(400, {"error": "tasa tiene que ser un número"})
        if not 0 <= tasa <= 1:
            return self._responder(400, {"error": "tasa va de 0 a 1"})
        estado["tasa_error"] = tasa
        return self._responder(200, {"tasa_error": tasa})

    def log_message(self, formato, *args):  # logs en una línea, a stdout
        print(f"{self.address_string()} {formato % args}", flush=True)


def crear_servidor(puerto=8080):
    return ThreadingHTTPServer(("0.0.0.0", puerto), Manejador)


def main():
    servidor = crear_servidor(int(os.environ.get("PORT", "8080")))

    def apagar(*_):  # SIGTERM de Kubernetes: deja de estar listo y cierra ordenado
        estado["listo"] = False
        threading.Thread(target=servidor.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, apagar)
    print(f"Escuchando en :{servidor.server_port} (versión {VERSION})", flush=True)
    servidor.serve_forever()


if __name__ == "__main__":
    main()
