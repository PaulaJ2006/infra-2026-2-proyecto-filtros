# Despachador: lee el lote del volumen, lo reparte entre los trabajadores y
# reporta el throughput.
#
# Se construye desde la raíz del repositorio, igual que el trabajador:
#
#   docker build -f despachador/Dockerfile -t despachador .
#
# El lote de 64 imágenes no se versiona (.gitignore excluye los .ppm), así
# que el contenedor lo genera con el generador del motor la primera vez que
# arranca. Por eso trae también una etapa de compilación, que solo produce
# el binario de generar.

# --- Etapa 1: compilar el generador -----------------------------------------
FROM python:3.12-slim-bookworm AS compilador

RUN apt-get update \
    && apt-get install -y --no-install-recommends g++ make \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src/motor
COPY motor/ ./
RUN make clean && make generar

# --- Etapa 2: la imagen que corre --------------------------------------------
FROM python:3.12-slim-bookworm

WORKDIR /app

COPY despachador/requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY --from=compilador /src/motor/generar /usr/local/bin/generar
COPY despachador/ ./
RUN chmod +x /app/preparar_lote.sh

# /datos se crea aquí con el usuario del despachador como dueño: Docker copia
# esos permisos al volumen la primera vez que lo monta, y sin esto el volumen
# quedaría de root y el despachador no podría escribir el lote.
RUN useradd --system --no-create-home despachador \
    && mkdir -p /datos \
    && chown despachador:despachador /datos
USER despachador

# Los valores por defecto del lote del enunciado. Compose y el ConfigMap los
# sobrescriben.
ENV URL_TRABAJADOR=http://trabajador:8000 \
    CONCURRENCIA=8 \
    FILTROS=gris,gaussiano,sobel,otsu \
    DATOS=/datos \
    IMAGENES=64 \
    LADO=1024 \
    PYTHONUNBUFFERED=1

# Primero se asegura de que el lote exista y después corre el despachador.
ENTRYPOINT ["/app/preparar_lote.sh"]
CMD ["python", "app.py"]
