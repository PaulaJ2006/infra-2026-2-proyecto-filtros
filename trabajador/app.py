"""Capa HTTP del trabajador: recibe una imagen, llama al motor y devuelve el resultado.

Rutas:

    POST /procesar?filtros=gris,gaussiano,sobel,otsu
        Cuerpo: una imagen PPM (P6) o PGM (P5) en binario.
        200: la imagen resultante, con las cabeceras X-Tiempo-Ms y X-Hilos.
        400: filtro desconocido, cadena que no se puede aplicar o imagen
             ilegible. El cuerpo es el motivo, en texto.
    GET /healthz   el proceso está vivo.
    GET /readyz    el motor existe, arranca y contesta: 200; si no, 503 con el
                   motivo. Se ejecuta de verdad (sin argumentos, ~2 ms).

Solo usa la biblioteca estándar: no hay nada que instalar con pip.
"""

import os
import signal
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

# Una imagen de 1024x1024 a color pesa unos 3 MB; el límite deja holgura para
# imágenes mucho más grandes sin dejar que un cuerpo desmedido llene la memoria.
MAXIMO_POR_DEFECTO = 64 * 1024 * 1024

# Si el motor tarda más que esto, algo anda mal (un lote entero de 64 imágenes
# de 1024x1024 tarda segundos, no minutos).
LIMITE_DE_TIEMPO_S = 120


# Arrancar el motor sin argumentos tarda unos 2 ms. El tiempo de espera solo
# existe para que una sonda no se quede colgada si el motor se atasca.
TIEMPO_READYZ_S = 2


def comprobar_motor(motor):
    """Devuelve (True, "") si el motor arranca y contesta como el motor.

    No basta con que el archivo exista y sea ejecutable: un binario corrupto, o
    uno al que le falta una biblioteca (libgomp, la de OpenMP), existe y es
    ejecutable y aun así no corre. Se ejecuta sin argumentos, y el motor
    responde imprimiendo su uso y saliendo con código 2 sin leer ninguna
    imagen. Esa respuesta es la que se exige: un binario que sale con 0, o con
    el 127 con que el cargador mata a uno al que le falta una biblioteca, o que
    imprime otra cosa, no es este motor.
    """
    try:
        proceso = subprocess.run([motor], capture_output=True, timeout=TIEMPO_READYZ_S)
    except subprocess.TimeoutExpired:
        return False, "no contestó en %s s" % TIEMPO_READYZ_S
    except OSError as error:
        return False, "no se pudo ejecutar: %s" % error
    if proceso.returncode != 2 or not proceso.stderr.startswith(b"uso:"):
        detalle = proceso.stderr.decode("utf-8", "replace").strip().splitlines()
        return False, "salió con código %d%s" % (
            proceso.returncode,
            ": " + detalle[0] if detalle else "",
        )
    return True, ""


def hilos_del_motor():
    """Cuántos hilos de OpenMP usa el motor.

    El motor lee OMP_NUM_THREADS al arrancar; si no está fijada, OpenMP usa
    todos los núcleos que ve el proceso. Se informa en cada respuesta para
    que cada medición diga con cuántos hilos se tomó.
    """
    valor = os.environ.get("OMP_NUM_THREADS", "").split(",")[0].strip()
    if valor.isdigit() and int(valor) > 0:
        return int(valor)
    return os.cpu_count() or 1


class Trabajador(BaseHTTPRequestHandler):
    # HTTP/1.1 deja la conexión abierta entre peticiones, así que el
    # despachador no paga un saludo TCP por cada una de las 64 imágenes. A
    # cambio, toda respuesta lleva Content-Length y el cuerpo de cada petición
    # se lee completo, o la siguiente petición leería los restos de esta.
    protocol_version = "HTTP/1.1"
    server_version = "trabajador"

    def log_message(self, formato, *args):
        sys.stderr.write("%s %s\n" % (self.log_date_time_string(), formato % args))

    def responder(self, codigo, cuerpo=b"", tipo="text/plain; charset=utf-8", cabeceras=()):
        if isinstance(cuerpo, str):
            cuerpo = cuerpo.encode("utf-8")
        self.send_response(codigo)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(cuerpo)))
        for nombre, valor in cabeceras:
            self.send_header(nombre, valor)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(cuerpo)

    def descartar_cuerpo(self):
        """Lee y tira el cuerpo de una petición que se va a rechazar.

        Si el servidor respondiera y cerrara sin leerlo, un cliente que aún
        está enviando recibiría un reset de conexión en lugar del 400. Un
        cuerpo mayor que el máximo no se lee: ahí se cierra la conexión.
        """
        try:
            largo = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            largo = 0
        if 0 < largo <= self.server.maximo:
            self.rfile.read(largo)
        elif largo > self.server.maximo:
            self.close_connection = True

    def do_GET(self):
        ruta = urlsplit(self.path).path
        if ruta == "/healthz":
            self.responder(200, "ok\n")
        elif ruta == "/readyz":
            listo, motivo = comprobar_motor(self.server.motor)
            if listo:
                self.responder(200, "listo\n")
            else:
                self.responder(503, "el motor %s no responde: %s\n" % (self.server.motor, motivo))
        elif ruta == "/procesar":
            self.responder(405, "usa POST\n", cabeceras=[("Allow", "POST")])
        else:
            self.responder(404, "no existe %s\n" % ruta)

    def do_POST(self):
        partes = urlsplit(self.path)
        if partes.path != "/procesar":
            self.descartar_cuerpo()
            self.responder(404, "no existe %s\n" % partes.path)
            return

        # Qué filtros: se valida antes de leer el cuerpo, que es lo caro.
        pedidos = parse_qs(partes.query).get("filtros", [""])[0]
        filtros = [f for f in pedidos.split(",") if f]
        if not filtros:
            self.descartar_cuerpo()
            self.responder(400, "falta el parámetro filtros, por ejemplo ?filtros=gris,sobel\n")
            return

        try:
            largo = int(self.headers.get("Content-Length", ""))
        except ValueError:
            self.close_connection = True
            self.responder(411, "falta Content-Length\n")
            return
        if largo <= 0:
            self.close_connection = True
            self.responder(400, "el cuerpo está vacío: se espera una imagen PPM o PGM\n")
            return
        if largo > self.server.maximo:
            # No se lee un cuerpo que no se va a usar; se cierra la conexión
            # para que sus bytes no se tomen por la siguiente petición.
            self.close_connection = True
            self.responder(413, "el cuerpo pasa del máximo de %d bytes\n" % self.server.maximo)
            return
        imagen = self.rfile.read(largo)
        if len(imagen) != largo:
            self.close_connection = True
            self.responder(400, "el cuerpo llegó incompleto\n")
            return

        with tempfile.TemporaryDirectory(prefix="trabajador-") as carpeta:
            entrada = os.path.join(carpeta, "entrada")
            salida = os.path.join(carpeta, "salida")
            with open(entrada, "wb") as f:
                f.write(imagen)

            inicio = time.perf_counter()
            try:
                # Sin shell: la cadena de filtros viaja como un solo argumento,
                # así que nada de lo que mande el cliente se interpreta.
                proceso = subprocess.run(
                    [self.server.motor, ",".join(filtros), entrada, salida],
                    capture_output=True,
                    timeout=LIMITE_DE_TIEMPO_S,
                )
            except subprocess.TimeoutExpired:
                self.responder(504, "el motor pasó de %d s\n" % LIMITE_DE_TIEMPO_S)
                return
            except OSError as error:
                self.responder(500, "no se pudo ejecutar el motor: %s\n" % error)
                return
            milisegundos = (time.perf_counter() - inicio) * 1000.0

            if proceso.returncode == 1:
                # El motor sale con 1 cuando rechaza lo que recibió: filtro
                # desconocido, cadena imposible o imagen ilegible. Es culpa
                # de la petición, no del servidor.
                motivo = proceso.stderr.decode("utf-8", "replace").strip()
                self.responder(400, (motivo or "el motor rechazó la petición") + "\n")
                return
            if proceso.returncode != 0:
                # Cualquier otro código (uso incorrecto, o una señal con
                # código negativo) es una falla nuestra.
                detalle = proceso.stderr.decode("utf-8", "replace").strip()
                sys.stderr.write("motor terminó con %d: %s\n" % (proceso.returncode, detalle))
                self.responder(500, "el motor falló (código %d)\n" % proceso.returncode)
                return

            with open(salida, "rb") as f:
                resultado = f.read()

        self.responder(
            200,
            resultado,
            tipo="application/octet-stream",
            cabeceras=[
                ("X-Tiempo-Ms", "%.3f" % milisegundos),
                ("X-Hilos", str(hilos_del_motor())),
            ],
        )


def crear_servidor(direccion, motor, maximo=MAXIMO_POR_DEFECTO):
    servidor = ThreadingHTTPServer(direccion, Trabajador)
    servidor.motor = motor
    servidor.maximo = maximo
    # Los hilos de las peticiones no impiden que el proceso termine.
    servidor.daemon_threads = True
    return servidor


def main():
    motor = os.environ.get("MOTOR", "./motor")
    puerto = int(os.environ.get("PUERTO", "8000"))
    servidor = crear_servidor(("0.0.0.0", puerto), motor)

    # Kubernetes detiene los pods con SIGTERM, y Python como proceso 1 lo
    # ignora si no tiene manejador: el pod tardaría el periodo de gracia
    # entero (30 s) y terminaría con SIGKILL. shutdown() espera a que el
    # bucle de serve_forever() salga, así que no se puede llamar desde el
    # mismo hilo que lo ejecuta: va en otro.
    def al_terminar(_senal, _marco):
        threading.Thread(target=servidor.shutdown).start()

    signal.signal(signal.SIGTERM, al_terminar)

    sys.stderr.write(
        "trabajador en el puerto %d, motor %s, %d hilos\n" % (puerto, motor, hilos_del_motor())
    )
    try:
        servidor.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        servidor.server_close()


if __name__ == "__main__":
    main()
