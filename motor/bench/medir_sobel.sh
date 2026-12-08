#!/usr/bin/env bash
# Mide Sobel para la tabla T/S/E: la versión secuencial y la paralela con 1,
# 2, 4 y 8 hilos, sobre la imagen de medición ya pasada a gris (Sobel solo
# acepta un canal).
#
#   bash bench/medir_sobel.sh imagen.ppm
#
# Deja dos archivos con las columnas de motor.csv, para que se puedan sumar
# a la tabla consolidada sin cambiarlas:
#   ../mediciones/sobel-secuencial.csv  la versión secuencial (T_s)
#   ../mediciones/sobel.csv             la versión paralela con p hilos (T_p)
# Van separados porque las dos tienen hilos = 1 y en un solo archivo no se
# distinguirían.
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
