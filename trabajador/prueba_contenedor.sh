#!/usr/bin/env bash
# Prueba la imagen del trabajador ya construida: la arranca, le manda una
# imagen de verdad y comprueba que se detiene como Kubernetes se lo pide.
#
#   docker build -f trabajador/Dockerfile -t trabajador:ci .
#   bash trabajador/prueba_contenedor.sh trabajador:ci
#
# Las pruebas de test_app.py corren el servidor fuera del contenedor. Esta
# comprueba lo que solo existe dentro: que el binario del motor compilado en
# la primera etapa arranca en la imagen final (con libgomp), que la capa HTTP
# lo encuentra y que OMP_NUM_THREADS llega hasta la respuesta.
set -uo pipefail

imagen="${1:?uso: prueba_contenedor.sh <imagen>}"
cd "$(dirname "$0")/.."
entrada="motor/tests/datos/entrada.ppm"
trabajo=$(mktemp -d)
fallos=0
contenedor=""

limpiar() {
    [ -n "$contenedor" ] && docker rm -f "$contenedor" > /dev/null 2>&1
    rm -rf "$trabajo"
}
trap limpiar EXIT

revisar() {
    # revisar "descripción" <condición de shell>
    local nombre="$1"
    shift
    if "$@"; then
        echo "  ok    $nombre"
    else
        echo "  FALLA $nombre"
        fallos=$((fallos + 1))
    fi
}

# Puerto libre elegido por Docker, solo en la interfaz local.
contenedor=$(docker run -d -p 127.0.0.1::8000 -e OMP_NUM_THREADS=2 "$imagen") || exit 1
puerto=$(docker port "$contenedor" 8000/tcp | head -n 1 | sed 's/.*://')
base="http://127.0.0.1:$puerto"

echo "Arranque:"
listo=no
for _ in $(seq 1 30); do
    if curl -fs "$base/readyz" > /dev/null 2>&1; then
        listo=si
        break
    fi
    sleep 1
done
revisar "/readyz responde antes de 30 s" test "$listo" = si
if [ "$listo" = no ]; then
    echo "--- logs del contenedor:"
    docker logs "$contenedor" 2>&1 | tail -20
    exit 1
fi
revisar "/healthz responde 200" \
    test "$(curl -s -o /dev/null -w '%{http_code}' "$base/healthz")" = 200

echo "Procesar una imagen:"
curl -s -D "$trabajo/cabeceras" -o "$trabajo/salida.pgm" \
    --data-binary "@$entrada" "$base/procesar?filtros=gris" > /dev/null
revisar "gris devuelve 200" grep -q "^HTTP/1.1 200" "$trabajo/cabeceras"
revisar "la salida es un PGM (P5)" test "$(head -c 2 "$trabajo/salida.pgm")" = P5
revisar "trae X-Tiempo-Ms" grep -qi "^x-tiempo-ms:" "$trabajo/cabeceras"
revisar "X-Hilos vale 2, el OMP_NUM_THREADS del contenedor" \
    grep -qi "^x-hilos: 2" "$trabajo/cabeceras"

echo "Peticiones rechazadas:"
revisar "un filtro desconocido responde 400" \
    test "$(curl -s -o /dev/null -w '%{http_code}' --data-binary "@$entrada" \
        "$base/procesar?filtros=nosexiste")" = 400
revisar "sobel sobre una imagen de color responde 400" \
    test "$(curl -s -o /dev/null -w '%{http_code}' --data-binary "@$entrada" \
        "$base/procesar?filtros=sobel")" = 400

echo "Un motor que no responde:"
# La sonda de readiness tiene que ejecutar el motor, no solo mirar que exista:
# /bin/true existe, es ejecutable y corre, pero no contesta como el motor. Un
# binario al que le falta libgomp falla igual, por otra vía.
roto=$(docker run -d -p 127.0.0.1::8000 -e MOTOR=/bin/true "$imagen") || exit 1
puerto_roto=$(docker port "$roto" 8000/tcp | head -n 1 | sed 's/.*://')
vivo=no
for _ in $(seq 1 30); do
    if curl -fs "http://127.0.0.1:$puerto_roto/healthz" > /dev/null 2>&1; then
        vivo=si
        break
    fi
    sleep 1
done
revisar "con un motor que no es el motor, /healthz responde 200 (el proceso vive)" \
    test "$vivo" = si
revisar "y /readyz responde 503 (no se le manda tráfico)" \
    test "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$puerto_roto/readyz")" = 503
docker rm -f "$roto" > /dev/null 2>&1

echo "Parada:"
# Kubernetes detiene los pods con SIGTERM. Un proceso 1 de Python sin manejador
# lo ignora y termina muerto con SIGKILL a los 30 s (código 137).
inicio=$(date +%s)
docker kill --signal=SIGTERM "$contenedor" > /dev/null
codigo=$(docker wait "$contenedor")
segundos=$(($(date +%s) - inicio))
revisar "SIGTERM termina el proceso con código 0 (no 137)" test "$codigo" = 0
revisar "y lo hace en menos de 10 s (tardó $segundos s)" test "$segundos" -lt 10

echo
if [ "$fallos" -eq 0 ]; then
    echo "la imagen pasó todas las pruebas"
else
    echo "$fallos prueba(s) de la imagen fallaron"
fi
exit "$fallos"
