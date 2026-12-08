#!/usr/bin/env bash
# Mide Sobel secuencial y paralelo (1, 2, 4, 8 hilos) para la tabla T/S/E.
#   bash bench/medir_sobel.sh imagen.ppm
# Secuencial y paralelo van en CSV separados porque ambos tienen hilos = 1.
set -euo pipefail

if [ $# -ne 1 ]; then
    echo "uso: bash bench/medir_sobel.sh <imagen.ppm>" >&2
    exit 2
fi

imagen="$1"
repeticiones=11
temporal="$(mktemp -t sobel-medicion)"
gris="$temporal.pgm"
trap 'rm -f "$temporal" "$gris"' EXIT

./motor gris "$imagen" "$gris" > /dev/null

encabezado="filtro,hilos,repeticion,milisegundos"
echo "$encabezado" > ../mediciones/sobel-secuencial.csv
./arnes sobel "$gris" "$repeticiones" --secuencial >> ../mediciones/sobel-secuencial.csv

echo "$encabezado" > ../mediciones/sobel.csv
for hilos in 1 2 4 8; do
    OMP_NUM_THREADS="$hilos" ./arnes sobel "$gris" "$repeticiones" >> ../mediciones/sobel.csv
done
