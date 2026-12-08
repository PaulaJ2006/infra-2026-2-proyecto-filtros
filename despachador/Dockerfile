# Despachador: reparte el lote entre los trabajadores y reporta el throughput.
# Construir desde la raíz: docker build -f despachador/Dockerfile -t despachador .

# Etapa 1: compilar el generador, con el que se crea el lote al arrancar.
FROM python:3.12-slim-bookworm AS compilador

RUN apt-get update \
    && apt-get install -y --no-install-recommends g++ make \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src/motor
COPY motor/ ./
RUN make clean && make generar

# Etapa 2: imagen final.
FROM python:3.12-slim-bookworm

WORKDIR /app

COPY despachador/requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY --from=compilador /src/motor/generar /usr/local/bin/generar
COPY despachador/ ./
RUN chmod +x /app/preparar_lote.sh

# /datos con dueño despachador, para que el volumen no quede de root.
RUN useradd --system --no-create-home despachador \
    && mkdir -p /datos \
    && chown despachador:despachador /datos
USER despachador

# Valores por defecto del lote; Compose y el ConfigMap los sobrescriben.
ENV URL_TRABAJADOR=http://trabajador:8000 \
    CONCURRENCIA=8 \
    FILTROS=gris,gaussiano,sobel,otsu \
    DATOS=/datos \
    IMAGENES=64 \
    LADO=1024 \
    PYTHONUNBUFFERED=1

ENTRYPOINT ["/app/preparar_lote.sh"]
CMD ["python", "app.py"]
