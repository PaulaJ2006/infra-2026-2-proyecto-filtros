# Trabajador: el motor en C++ y la capa HTTP en Python en un mismo contenedor.
#
# Se construye desde la raíz del repositorio, porque el motor vive en motor/
# y no dentro de trabajador/:
#
#   docker build -f trabajador/Dockerfile -t trabajador .
#
# Dos etapas: la primera tiene el compilador y produce el binario; la segunda
# solo tiene Python y el binario ya hecho, sin g++ ni el código fuente.

# --- Etapa 1: compilar y probar el motor ------------------------------------
# La misma distribución que la etapa final (Debian bookworm). Si el binario se
# compilara con un g++ más nuevo que el de la imagen final, pediría una
# libstdc++ que esa imagen no tiene y fallaría al arrancar.
FROM python:3.12-slim-bookworm AS compilador

RUN apt-get update \
    && apt-get install -y --no-install-recommends g++ make \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src/motor
COPY motor/ ./

# Compila con los avisos del Makefile (-Wall -Wextra) y corre las pruebas de
# corrección. Si una prueba falla, la imagen no se construye.
RUN make clean && make pruebas

# --- Etapa 2: la imagen que corre --------------------------------------------
FROM python:3.12-slim-bookworm

# libgomp1 es la biblioteca de OpenMP que el motor carga al arrancar.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libgomp1 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Las dependencias van antes que el código: si solo cambia el código, Docker
# reutiliza la capa ya instalada.
COPY trabajador/requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY --from=compilador /src/motor/motor /app/motor
COPY trabajador/ ./

# El proceso no corre como root: si la capa HTTP tuviera una falla, quien la
# aprovechara no tendría permisos sobre el contenedor.
RUN useradd --system --no-create-home trabajador
USER trabajador

# MOTOR le dice a la capa HTTP dónde está el binario. OMP_NUM_THREADS lo
# sobrescriben Compose y el ConfigMap; este es solo el valor por defecto.
ENV MOTOR=/app/motor \
    OMP_NUM_THREADS=2 \
    PYTHONUNBUFFERED=1

EXPOSE 8000

# Python corre como proceso 1 del contenedor, y el proceso 1 ignora SIGTERM
# si no tiene un manejador: Docker esperaba 10 s y lo mataba con SIGKILL
# (código 137). SIGINT sí lo atiende Python por defecto, así que el
# contenedor se detiene en cuanto se le pide.
STOPSIGNAL SIGINT

CMD ["python", "app.py"]
