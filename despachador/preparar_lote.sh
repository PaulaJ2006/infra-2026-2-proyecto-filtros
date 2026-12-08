#!/bin/sh
# Genera el lote en $DATOS/entrada si falta (no se versiona, ~200 MB) y
# luego ejecuta el despachador.
set -eu

entrada="$DATOS/entrada"
salida="$DATOS/salida"
mkdir -p "$entrada" "$salida"

existentes=$(find "$entrada" -name '*.ppm' | wc -l)
if [ "$existentes" -lt "$IMAGENES" ]; then
    echo "preparando el lote: $IMAGENES imágenes de ${LADO}x${LADO} en $entrada"
    i=1
    while [ "$i" -le "$IMAGENES" ]; do
        generar "$(printf '%s/img%03d.ppm' "$entrada" "$i")" "$LADO" "$LADO" > /dev/null
        i=$((i + 1))
    done
fi

exec "$@"
