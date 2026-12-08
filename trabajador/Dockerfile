# Trabajador: motor en C++ y capa HTTP en Python.
# Construir desde la raíz: docker build -f trabajador/Dockerfile -t trabajador .

# Etapa 1: compilar y probar el motor (misma base que la final, para que coincida la libstdc++).
FROM python:3.12-slim-bookworm AS compilador

RUN apt-get update \
    && apt-get install -y --no-install-recommends g++ make \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src/motor
COPY motor/ ./

# Si una prueba falla, la imagen no se construye.
RUN make clean && make pruebas

# Etapa 2: imagen final, sin compilador ni código fuente.
FROM python:3.12-slim-bookworm

# Runtime de OpenMP.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libgomp1 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY trabajador/requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY --from=compilador /src/motor/motor /app/motor
COPY trabajador/ ./

RUN useradd --system --no-create-home trabajador
USER trabajador

# OMP_NUM_THREADS se sobrescribe desde Compose o el ConfigMap.
ENV MOTOR=/app/motor \
    OMP_NUM_THREADS=2 \
    PYTHONUNBUFFERED=1

EXPOSE 8000

# Como PID 1, Python ignora SIGTERM pero sí atiende SIGINT.
STOPSIGNAL SIGINT

CMD ["python", "app.py"]
