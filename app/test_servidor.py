"""Pruebas de la API con la biblioteca estándar: levanta el servidor en un puerto libre y le pega por HTTP."""
import json
import os
import threading
import unittest
import urllib.error
import urllib.request

os.environ["API_TOKEN"] = "token-de-prueba"
import servidor  # noqa: E402  (el token se lee al importar)


class PruebasApi(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = servidor.crear_servidor(0)
        cls.base = f"http://127.0.0.1:{cls.srv.server_port}"
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def setUp(self):
        servidor.estado.update(tasa_error=0.0, listo=True)

    def pedir(self, ruta, metodo="GET", token=None):
        req = urllib.request.Request(self.base + ruta, method=metodo)
        if token is not None:
            req.add_header("Authorization", f"Bearer {token}")
        try:
            with urllib.request.urlopen(req) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()

    def test_salud_y_preparacion(self):
        self.assertEqual(self.pedir("/healthz")[0], 200)
        self.assertEqual(self.pedir("/readyz")[0], 200)
        servidor.estado["listo"] = False
        self.assertEqual(self.pedir("/readyz")[0], 503)

    def test_inicio_responde_version(self):
        codigo, cuerpo = self.pedir("/")
        self.assertEqual(codigo, 200)
        self.assertIn("version", json.loads(cuerpo))

    def test_metricas_cuentan_pedidos(self):
        self.pedir("/")
        codigo, cuerpo = self.pedir("/metrics")
        self.assertEqual(codigo, 200)
        self.assertIn('http_requests_total{codigo="200",ruta="/"}', cuerpo)

    def test_rutas_desconocidas_no_crean_series_nuevas(self):
        # Cada path distinto como etiqueta haría crecer la memoria sin límite (cardinalidad)
        self.assertEqual(self.pedir("/no-existe-12345")[0], 404)
        cuerpo = self.pedir("/metrics")[1]
        self.assertNotIn("no-existe-12345", cuerpo)
        self.assertIn('http_requests_total{codigo="404",ruta="otra"}', cuerpo)

    def test_caos_exige_token(self):
        self.assertEqual(self.pedir("/admin/caos?tasa=1", "POST")[0], 401)
        self.assertEqual(self.pedir("/admin/caos?tasa=1", "POST", token="otro")[0], 401)

    def test_sin_token_configurado_rechaza_todo(self):
        # Cloud Run corre sin API_TOKEN: «Bearer » vacío no puede activar el modo caos
        anterior, servidor.TOKEN = servidor.TOKEN, ""
        try:
            self.assertEqual(self.pedir("/admin/caos?tasa=1", "POST", token="")[0], 401)
        finally:
            servidor.TOKEN = anterior

    def test_metricas_publicas_sin_metadatos_ni_horas(self):
        # La demo es pública: sólo las métricas de la app, sin series *_created (traen una hora) ni datos del proceso
        cuerpo = self.pedir("/metrics")[1]
        for prohibido in ("_created", "python_info", "process_", "python_gc"):
            self.assertNotIn(prohibido, cuerpo)

    def test_caos_con_tasa_1_devuelve_500(self):
        self.assertEqual(self.pedir("/admin/caos?tasa=1", "POST", token="token-de-prueba")[0], 200)
        self.assertEqual(self.pedir("/")[0], 500)

    def test_caos_rechaza_tasa_invalida(self):
        self.assertEqual(self.pedir("/admin/caos?tasa=2", "POST", token="token-de-prueba")[0], 400)
        self.assertEqual(self.pedir("/admin/caos?tasa=x", "POST", token="token-de-prueba")[0], 400)


if __name__ == "__main__":
    unittest.main()
