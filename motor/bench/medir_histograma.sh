#!/usr/bin/env bash
# Mide las tres formas de contar el histograma dentro de la ecualización y la
# versión secuencial, con 1, 2, 4 y 8 hilos, y deja la tabla en
# mediciones/histograma.csv.
#
#   ./generar /tmp/medicion.ppm 4096 4096
#   bash bench/medir_histograma.sh /tmp/medicion.ppm
#
# Las variantes son:
#   ecualizar_secuencial    un hilo, sin OpenMP en la región
#   ecualizar_atomico       un solo histograma compartido, `omp atomic` por píxel
#   ecualizar_sin_relleno   un histograma por hilo, contiguos en memoria
#   ecualizar               un histograma por hilo, cada uno alineado a 64 B
#
# La ecualización necesita un canal, así que la imagen de color se pasa antes
# por `gris`. Esa conversión queda fuera del cronómetro del arnés.
set -euo pipefail

if [ $# -ne 1 ]; then
    echo "uso: bash bench/medir_histograma.sh <imagen.ppm>" >&2
    exit 2
fi

imagen="$1"
# Por defecto, los hilos del enunciado. Para ver qué pasa al pasar de los
# núcleos físicos de la máquina:
#   HILOS="1 2 4 5 6 7 8 12" SALIDA=../mediciones/histograma-nucleos.csv \
#       bash bench/medir_histograma.sh /tmp/medicion.ppm
salida="${SALIDA:-../mediciones/histograma.csv}"
hilos_a_medir="${HILOS:-1 2 4 8}"
# Veintiuna corridas por punto. Las dos primeras salen más lentas (a 4 hilos,
# 20 ms contra 12 ms en régimen) y el arnés solo descarta la primera. Con 20
# corridas útiles, la mediana absorbe la segunda sin tener que descartarla.
repeticiones=21

trabajo=$(mktemp -d)
trap 'rm -rf "$trabajo"' EXIT
./motor gris "$imagen" "$trabajo/gris.pgm"

echo "filtro,hilos,repeticion,milisegundos" > "$salida"

# La versión secuencial lleva siempre un hilo; el arnés la llama "ecualizar",
# igual que a la paralela, así que se renombra para no confundirlas.
./arnes ecualizar "$trabajo/gris.pgm" "$repeticiones" --secuencial 2> /dev/null \
    | sed 's/^ecualizar,/ecualizar_secuencial,/' >> "$salida"

for filtro in ecualizar_atomico ecualizar_sin_relleno ecualizar; do
    for hilos in $hilos_a_medir; do
        OMP_NUM_THREADS="$hilos" ./arnes "$filtro" "$trabajo/gris.pgm" "$repeticiones" \
            2> /dev/null >> "$salida"
    done
done

echo "escrito $salida con $(( $(wc -l < "$salida") - 1 )) filas"
