#!/bin/sh
# Deja el lote en $DATOS/entrada si todavía no está, y después le pasa el
# control a la orden del contenedor (el despachador).
#
# El lote no se versiona: son 64 imágenes de 1024x1024, unos 200 MB. El
# generador del motor produce siempre el mismo archivo para el mismo tamaño,
# así que generarlo aquí da el mismo lote en cualquier máquina sin pasos
# manuales: con eso Compose levanta todo con una sola orden.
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
