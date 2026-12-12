#!/usr/bin/env bash
# Mide el gaussiano antes y después de la optimización de localidad, con el
# mismo arnés, sobre la imagen de medición a color y en gris.
#
#   bash bench/medir_localidad.sh <imagen.ppm> <arnes-antes>
#
# <arnes-antes> es el arnés compilado desde el commit anterior a la
# optimización (ver la sección de localidad en docs/02-motor.md). El de
# después es ./arnes. Las dos versiones se alternan para que la carga de
# fondo de la máquina les toque a las dos por igual.
set -euo pipefail

if [ $# -ne 2 ]; then
    echo "uso: bash bench/medir_localidad.sh <imagen.ppm> <arnes-antes>" >&2
    exit 2
fi

imagen="$1"
antes="$2"
despues="./arnes"
repeticiones=11
salida="../mediciones/gaussiano-localidad.csv"
temporal="$(mktemp -t gaussiano-localidad)"
gris="$temporal.pgm"
trap 'rm -f "$temporal" "$gris"' EXIT

./motor gris "$imagen" "$gris" > /dev/null

echo "filtro,hilos,repeticion,milisegundos" > "$salida"
for entrada in "$gris" "$imagen"; do
    if [ "$entrada" = "$gris" ]; then tipo=gris; else tipo=color; fi
    for version in antes despues; do
        if [ "$version" = antes ]; then arnes="$antes"; else arnes="$despues"; fi
        "$arnes" gaussiano "$entrada" "$repeticiones" --secuencial \
            | sed "s/^gaussiano,/gaussiano_${version}_${tipo}_secuencial,/" >> "$salida"
        for hilos in 1 2 4 8; do
            OMP_NUM_THREADS="$hilos" "$arnes" gaussiano "$entrada" "$repeticiones" \
                | sed "s/^gaussiano,/gaussiano_${version}_${tipo},/" >> "$salida"
        done
    done
done

echo "escrito $salida con $(( $(wc -l < "$salida") - 1 )) filas"
