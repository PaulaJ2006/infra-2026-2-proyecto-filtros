"""Pruebas del trabajador contra el motor de verdad.

    cd motor && make && cd .. && python3 -m unittest trabajador/test_app.py -v

Levantan el servidor en un puerto libre dentro del proceso y le hablan por
HTTP. La salida del servicio se compara byte a byte con la que da el motor
llamado a mano: la capa HTTP no debe cambiar ni un píxel.
"""

import http.client
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest

AQUI = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, AQUI)

import app  # noqa: E402

MOTOR = os.environ.get("MOTOR", os.path.join(AQUI, "..", "motor", "motor"))
ENTRADA = os.path.join(AQUI, "..", "motor", "tests", "datos", "entrada.ppm")


def levantar(motor=MOTOR, maximo=app.MAXIMO_POR_DEFECTO):
    servidor = app.crear_servidor(("127.0.0.1", 0), motor, maximo)
    hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
    hilo.start()
    return servidor


def detener(servidor):
    servidor.shutdown()
    servidor.server_close()


@unittest.skipUnless(os.path.isfile(MOTOR), "falta compilar el motor: cd motor && make")
class PruebasDelTrabajador(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.servidor = levantar()
        cls.puerto = cls.servidor.server_address[1]
        with open(ENTRADA, "rb") as f:
            cls.imagen = f.read()

    @classmethod
    def tearDownClass(cls):
        detener(cls.servidor)

    def pedir(self, metodo, ruta, cuerpo=None, conexion=None):
        propia = conexion is None
        if propia:
            conexion = http.client.HTTPConnection("127.0.0.1", self.puerto, timeout=30)
        conexion.request(metodo, ruta, body=cuerpo)
        respuesta = conexion.getresponse()
        datos = respuesta.read()
        if propia:
            conexion.close()
        return respuesta, datos

    def con_el_motor(self, filtros):
        """La salida del motor llamado directamente, para comparar."""
        with tempfile.TemporaryDirectory() as carpeta:
            salida = os.path.join(carpeta, "salida")
            subprocess.run([MOTOR, filtros, ENTRADA, salida], check=True)
            with open(salida, "rb") as f:
                return f.read()

    def test_healthz(self):
        respuesta, _ = self.pedir("GET", "/healthz")
        self.assertEqual(respuesta.status, 200)

    def test_readyz_con_el_motor_disponible(self):
        respuesta, _ = self.pedir("GET", "/readyz")
        self.assertEqual(respuesta.status, 200)

    def readyz_con(self, motor):
        """Levanta un servidor con ese `motor` y devuelve (estado, cuerpo) de /readyz."""
        servidor = levantar(motor=motor)
        try:
            conexion = http.client.HTTPConnection("127.0.0.1", servidor.server_address[1])
            conexion.request("GET", "/readyz")
            respuesta = conexion.getresponse()
            cuerpo = respuesta.read().decode()
            conexion.close()
            return respuesta.status, cuerpo
        finally:
            detener(servidor)

    def falso_motor(self, contenido, ejecutable=True):
        """Escribe un archivo que hace de motor y devuelve su ruta."""
        carpeta = tempfile.mkdtemp(prefix="falso-motor-")
        self.addCleanup(shutil.rmtree, carpeta, ignore_errors=True)
        ruta = os.path.join(carpeta, "motor")
        with open(ruta, "wb") as f:
            f.write(contenido)
        os.chmod(ruta, 0o755 if ejecutable else 0o644)
        return ruta

    def test_readyz_sin_motor_responde_503(self):
        estado, _ = self.readyz_con("/no/existe/motor")
        self.assertEqual(estado, 503)

    def test_readyz_con_un_binario_corrupto_responde_503(self):
        # Existe y es ejecutable, pero no es un programa: es lo que pasaría con
        # un archivo truncado. La comprobación anterior (existe y es ejecutable)
        # lo daba por bueno.
        estado, cuerpo = self.readyz_con(self.falso_motor(b"\x00\x01basura\xff" * 50))
        self.assertEqual(estado, 503)
        self.assertIn("no se pudo ejecutar", cuerpo)

    def test_readyz_con_un_binario_que_no_es_el_motor_responde_503(self):
        # Corre y sale con 0: ejecutable y sano, pero no contesta como el motor.
        estado, cuerpo = self.readyz_con(self.falso_motor(b"#!/bin/sh\nexit 0\n"))
        self.assertEqual(estado, 503)
        self.assertIn("código 0", cuerpo)

    def test_readyz_con_el_error_del_cargador_responde_503(self):
        # Así sale un binario al que le falta libgomp: el cargador lo mata con
        # 127 antes de que empiece main().
        falso = b"#!/bin/sh\necho 'error while loading shared libraries: libgomp.so.1' >&2\nexit 127\n"
        estado, cuerpo = self.readyz_con(self.falso_motor(falso))
        self.assertEqual(estado, 503)
        self.assertIn("127", cuerpo)

    def test_readyz_con_un_motor_que_se_cuelga_responde_503_sin_quedarse_esperando(self):
        anterior = app.TIEMPO_READYZ_S
        app.TIEMPO_READYZ_S = 0.3
        try:
            inicio = time.monotonic()
            estado, cuerpo = self.readyz_con(self.falso_motor(b"#!/bin/sh\nexec sleep 30\n"))
            segundos = time.monotonic() - inicio
        finally:
            app.TIEMPO_READYZ_S = anterior
        self.assertEqual(estado, 503)
        self.assertIn("no contestó", cuerpo)
        self.assertLess(segundos, 5)

    def test_readyz_acepta_lo_que_contesta_como_el_motor(self):
        # El contrato: sin argumentos, uso en stderr y código 2.
        correcto = b"#!/bin/sh\necho 'uso: motor <filtros> <entrada> <salida>' >&2\nexit 2\n"
        estado, _ = self.readyz_con(self.falso_motor(correcto))
        self.assertEqual(estado, 200)

    def test_procesar_devuelve_lo_mismo_que_el_motor(self):
        for filtros in ("gris", "caja", "gris,caja"):
            with self.subTest(filtros=filtros):
                respuesta, datos = self.pedir("POST", "/procesar?filtros=" + filtros, self.imagen)
                self.assertEqual(respuesta.status, 200)
                self.assertEqual(datos, self.con_el_motor(filtros))

    def test_procesar_trae_las_cabeceras_de_medicion(self):
        respuesta, _ = self.pedir("POST", "/procesar?filtros=gris", self.imagen)
        self.assertGreater(float(respuesta.getheader("X-Tiempo-Ms")), 0)
        self.assertGreaterEqual(int(respuesta.getheader("X-Hilos")), 1)

    def test_x_hilos_sigue_a_omp_num_threads(self):
        anterior = os.environ.get("OMP_NUM_THREADS")
        os.environ["OMP_NUM_THREADS"] = "3"
        try:
            respuesta, _ = self.pedir("POST", "/procesar?filtros=gris", self.imagen)
            self.assertEqual(respuesta.getheader("X-Hilos"), "3")
        finally:
            if anterior is None:
                del os.environ["OMP_NUM_THREADS"]
            else:
                os.environ["OMP_NUM_THREADS"] = anterior

    def test_filtro_desconocido_es_400(self):
        respuesta, datos = self.pedir("POST", "/procesar?filtros=gris,nosexiste", self.imagen)
        self.assertEqual(respuesta.status, 400)
        self.assertIn("nosexiste", datos.decode())

    def test_cadena_imposible_es_400(self):
        # sobel necesita un canal y la imagen es de color.
        respuesta, datos = self.pedir("POST", "/procesar?filtros=sobel", self.imagen)
        self.assertEqual(respuesta.status, 400)
        self.assertIn("sobel", datos.decode())

    def test_imagen_ilegible_es_400(self):
        respuesta, _ = self.pedir("POST", "/procesar?filtros=gris", b"esto no es una imagen")
        self.assertEqual(respuesta.status, 400)

    def test_sin_filtros_es_400(self):
        for ruta in ("/procesar", "/procesar?filtros=", "/procesar?filtros=,,"):
            with self.subTest(ruta=ruta):
                respuesta, _ = self.pedir("POST", ruta, self.imagen)
                self.assertEqual(respuesta.status, 400)

    def test_cuerpo_vacio_es_400(self):
        respuesta, _ = self.pedir("POST", "/procesar?filtros=gris", b"")
        self.assertEqual(respuesta.status, 400)

    def test_cuerpo_mas_grande_que_el_maximo_es_413(self):
        servidor = levantar(maximo=len(self.imagen) - 1)
        try:
            conexion = http.client.HTTPConnection("127.0.0.1", servidor.server_address[1])
            conexion.request("POST", "/procesar?filtros=gris", body=self.imagen)
            self.assertEqual(conexion.getresponse().status, 413)
            conexion.close()
        finally:
            detener(servidor)

    def test_rutas_y_metodos_equivocados(self):
        self.assertEqual(self.pedir("GET", "/procesar")[0].status, 405)
        self.assertEqual(self.pedir("GET", "/nada")[0].status, 404)
        self.assertEqual(self.pedir("POST", "/nada", self.imagen)[0].status, 404)

    def test_la_conexion_se_reutiliza_tras_un_error(self):
        # Si el servidor no leyera el cuerpo de la petición rechazada, sus
        # bytes se tomarían por el inicio de la siguiente.
        conexion = http.client.HTTPConnection("127.0.0.1", self.puerto, timeout=30)
        try:
            malo, _ = self.pedir("POST", "/procesar?filtros=nosexiste", self.imagen, conexion)
            self.assertEqual(malo.status, 400)
            bueno, datos = self.pedir("POST", "/procesar?filtros=gris", self.imagen, conexion)
            self.assertEqual(bueno.status, 200)
            self.assertEqual(datos, self.con_el_motor("gris"))
        finally:
            conexion.close()

    def test_peticiones_a_la_vez_dan_cada_una_su_resultado(self):
        esperado = self.con_el_motor("gris,caja")
        resultados = []

        def pedir_una():
            _, datos = self.pedir("POST", "/procesar?filtros=gris,caja", self.imagen)
            resultados.append(datos)

        hilos = [threading.Thread(target=pedir_una) for _ in range(8)]
        for h in hilos:
            h.start()
        for h in hilos:
            h.join()
        self.assertEqual(len(resultados), 8)
        self.assertTrue(all(r == esperado for r in resultados))


if __name__ == "__main__":
    unittest.main()
