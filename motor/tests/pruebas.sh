#!/usr/bin/env bash
# Pruebas de corrección del motor. Cada filtro se compara contra la salida
# que el repositorio trae calculada, y después la versión paralela contra la
# secuencial sobre una imagen grande, donde el reparto entre hilos sí tiene
# efecto.
set -uo pipefail

cd "$(dirname "$0")/.."
fallos=0
trabajo=$(mktemp -d)
trap 'rm -rf "$trabajo"' EXIT

revisar() {
    local nombre="$1"
    shift
    if "$@" > "$trabajo/salida.txt" 2>&1; then
        echo "  ok    $nombre"
    else
        echo "  FALLA $nombre"
        sed 's/^/        /' "$trabajo/salida.txt"
        fallos=$((fallos + 1))
    fi
}

echo "Salida esperada, calculada aparte:"
./motor gris tests/datos/entrada.ppm "$trabajo/gris.pgm"
revisar "gris sobre la imagen de prueba" ./comparar "$trabajo/gris.pgm" tests/datos/gris.pgm
./motor caja tests/datos/entrada.ppm "$trabajo/caja.ppm"
revisar "caja sobre la imagen de prueba" ./comparar "$trabajo/caja.ppm" tests/datos/caja.ppm
# ecualizada.pgm lo escribió tests/referencia_ecualizar.py, que redondea con
# enteros y no comparte código con el motor.
./motor ecualizar tests/datos/contraste_bajo.pgm "$trabajo/ecualizada.pgm"
revisar "ecualizar sobre la imagen de prueba" \
    ./comparar "$trabajo/ecualizada.pgm" tests/datos/ecualizada.pgm

./motor gaussiano tests/datos/gris.pgm "$trabajo/gaussiano.pgm"
revisar "gaussiano sobre la imagen de prueba" \
    ./comparar "$trabajo/gaussiano.pgm" tests/datos/gaussiano.pgm
# Referencia generada con tests/referencia_sobel.py, independiente del motor.
./motor sobel tests/datos/gris.pgm "$trabajo/sobel.pgm"
revisar "sobel sobre la imagen de prueba" ./comparar "$trabajo/sobel.pgm" tests/datos/sobel.pgm

echo "Lectura y escritura:"
./motor gris tests/datos/gris.pgm "$trabajo/vuelta.pgm" 2> "$trabajo/err.txt"
if grep -q "tres canales" "$trabajo/err.txt"; then
    echo "  ok    gris rechaza una imagen de un canal"
else
    echo "  FALLA gris debería rechazar una imagen de un canal"
    fallos=$((fallos + 1))
fi
./motor caja tests/datos/gris.pgm "$trabajo/caja1.pgm"
revisar "caja sobre un canal escribe P5" bash -c \
    "head -c 2 '$trabajo/caja1.pgm' | grep -q P5"

echo "Paralelo contra secuencial, imagen de 512x512:"
./generar "$trabajo/grande.ppm" 512 512 > /dev/null
for filtro in gris caja; do
    ./motor "$filtro" "$trabajo/grande.ppm" "$trabajo/$filtro-par" 
    ./motor "$filtro" "$trabajo/grande.ppm" "$trabajo/$filtro-sec" --secuencial
    revisar "$filtro idéntico con uno y con varios hilos" \
        ./comparar "$trabajo/$filtro-par" "$trabajo/$filtro-sec"
done
# Sobel pide un canal; se compara con 1 y 8 hilos.
./motor gris "$trabajo/grande.ppm" "$trabajo/grande-gris.pgm"
./motor sobel "$trabajo/grande-gris.pgm" "$trabajo/sobel-sec" --secuencial
for hilos in 1 8; do
    OMP_NUM_THREADS="$hilos" ./motor sobel "$trabajo/grande-gris.pgm" "$trabajo/sobel-$hilos"
    revisar "sobel idéntico con $hilos hilo(s) y secuencial" \
        ./comparar "$trabajo/sobel-$hilos" "$trabajo/sobel-sec"
done

./motor gaussiano "$trabajo/grande.ppm" "$trabajo/gaussiano-sec" --secuencial
for hilos in 1 8; do
    OMP_NUM_THREADS="$hilos" ./motor gaussiano "$trabajo/grande.ppm" "$trabajo/gaussiano-$hilos"
    revisar "gaussiano idéntico con $hilos hilo(s) y secuencial" \
        ./comparar "$trabajo/gaussiano-$hilos" "$trabajo/gaussiano-sec"
done

# Ecualizar pide un canal. Se fija el número de hilos en 1 y en 8 porque el
# enunciado exige los dos.
./motor gris "$trabajo/grande.ppm" "$trabajo/grande-gris-eq.pgm"
./motor ecualizar "$trabajo/grande-gris-eq.pgm" "$trabajo/ecualizar-sec" --secuencial
for hilos in 1 8; do
    OMP_NUM_THREADS="$hilos" ./motor ecualizar "$trabajo/grande-gris-eq.pgm" "$trabajo/ecualizar-$hilos"
    revisar "ecualizar idéntico con $hilos hilo(s) y secuencial" \
        ./comparar "$trabajo/ecualizar-$hilos" "$trabajo/ecualizar-sec"
done

# Otsu pide un canal; se compara con 1 y 8 hilos.
./motor otsu "$trabajo/grande-gris.pgm" "$trabajo/otsu-sec" --secuencial
for hilos in 1 8; do
    OMP_NUM_THREADS="$hilos" ./motor otsu "$trabajo/grande-gris.pgm" "$trabajo/otsu-$hilos"
    revisar "otsu idéntico con $hilos hilo(s) y secuencial" \
        ./comparar "$trabajo/otsu-$hilos" "$trabajo/otsu-sec"
done

# La cadena completa del lote: gris, gaussiano, sobel y otsu.
cadena_lote=gris,gaussiano,sobel,otsu
./motor "$cadena_lote" "$trabajo/grande.ppm" "$trabajo/cadena-sec" --secuencial
for hilos in 1 8; do
    OMP_NUM_THREADS="$hilos" ./motor "$cadena_lote" "$trabajo/grande.ppm" "$trabajo/cadena-$hilos"
    revisar "cadena completa con $hilos hilo(s) y secuencial" \
        ./comparar "$trabajo/cadena-$hilos" "$trabajo/cadena-sec"
done

echo "Histograma, todas las variantes:"
revisar "las cuatro formas de contar coinciden con 1, 2 y 8 hilos" ./histogramas

echo "Gaussiano, separable contra directa:"
revisar "separable, directa y paralelo coinciden con 1, 2 y 8 hilos" ./gaussianos

echo "Filtro desconocido:"
# El motor sale con código 1 al rechazar la cadena, así que su salida se
# recoge antes de buscar en ella: con pipefail, la tubería heredaría ese
# código y la prueba fallaría por el motivo contrario al que busca.
queja=$(./motor nosexiste tests/datos/entrada.ppm "$trabajo/x" 2>&1 || true)
if printf '%s' "$queja" | grep -q "desconocido"; then
    echo "  ok    la cadena con un filtro inexistente se rechaza"
else
    echo "  FALLA una cadena con un filtro inexistente debería rechazarse"
    fallos=$((fallos + 1))
fi

echo "Cadenas que no se pueden aplicar:"
for caso in "sobel:un canal" "gris,gris:tres canales" "otsu:un canal" "ecualizar:un canal"; do
    cadena="${caso%%:*}"
    espera="${caso##*:}"
    queja=$(./motor "$cadena" tests/datos/entrada.ppm "$trabajo/x" 2>&1 || true)
    if printf '%s' "$queja" | grep -q "$espera"; then
        echo "  ok    $cadena se rechaza antes de aplicar nada"
    else
        echo "  FALLA $cadena debería rechazarse: $queja"
        fallos=$((fallos + 1))
    fi
done

echo
if [ "$fallos" -eq 0 ]; then
    echo "todas las pruebas pasaron"
else
    echo "$fallos prueba(s) fallaron"
fi
exit "$fallos"
