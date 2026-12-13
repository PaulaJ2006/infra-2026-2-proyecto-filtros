import csv
import os
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

URL = os.environ["URL_TRABAJADOR"]
CONCURRENCIA = int(os.environ["CONCURRENCIA"])
FILTROS = os.environ["FILTROS"]
DATOS = Path(os.environ["DATOS"])
ENTORNO = os.environ.get("ENTORNO", "local")
TRABAJADORES = os.environ.get("TRABAJADORES", "1")
CSV_SERVICIO = Path(os.environ.get("SERVICIO_CSV", "/mediciones/servicio.csv"))


def procesar(ruta):
    """Envía una imagen al trabajador y guarda la salida. Devuelve (nombre, ms, hilos)."""
    cuerpo = ruta.read_bytes()
    peticion = urllib.request.Request(
        url=URL + "/procesar?filtros=" + FILTROS,
        data=cuerpo,
        method="POST",
        headers={"Content-Type": "application/octet-stream"},
    )
    with urllib.request.urlopen(peticion, timeout=300) as respuesta:
        resultado = respuesta.read()
        tiempo_ms = float(respuesta.headers["X-Tiempo-Ms"])
        hilos = int(respuesta.headers["X-Hilos"])
        salida = DATOS / "salida" / (ruta.stem + ".pgm")
        salida.write_bytes(resultado)
    return ruta.name, tiempo_ms, hilos


def main():
    rutas = sorted((DATOS / "entrada").glob("*.ppm"))
    if not rutas:
        print("no hay imágenes en la entrada", file=sys.stderr)
        return 1
    (DATOS / "salida").mkdir(parents=True, exist_ok=True)


    inicio = time.perf_counter()
    with ThreadPoolExecutor(max_workers=CONCURRENCIA) as executor:
        resultados = list(executor.map(procesar, rutas))
    segundos = time.perf_counter() - inicio

    print(f"{len(rutas)} imágenes en {segundos:.2f} s -> {len(rutas) / segundos:.2f} imágenes/s")

    tiempo_motor = sum(r[1] for r in resultados) / len(resultados)
    print(f"hilos por trabajador: {resultados[0][2]}, tiempo medio del motor: {tiempo_motor:.0f} ms")

    with open(CSV_SERVICIO, "a", newline="") as f:
        writer = csv.writer(f)
        if f.tell() == 0:
            writer.writerow(["entorno", "trabajadores", "concurrencia", "imagenes", "segundos"])
        writer.writerow([ENTORNO, TRABAJADORES, CONCURRENCIA, len(rutas), segundos])
    return 0


if __name__ == "__main__":
    sys.exit(main())