#!/usr/bin/env bash
# Borra el clúster y deja la evidencia en mediciones/nube/apagado.txt.
#   bash deploy/nube/apagar.sh <id-del-proyecto> <clúster> <región-o-zona>
# Primero se borran los recursos de Kubernetes para liberar el disco del PVC,
# que puede quedar huérfano (y cobrando) si solo se borra el clúster.
set -euo pipefail

if [ $# -ne 3 ]; then
    echo "uso: bash deploy/nube/apagar.sh <id-del-proyecto> <clúster> <ubicación>" >&2
    exit 2
fi

proyecto="$1"
cluster="$2"
ubicacion="$3"

cd "$(dirname "$0")/../.."
mkdir -p mediciones/nube
evidencia="mediciones/nube/apagado.txt"

registrar() {
    {
        echo "\$ $*"
        "$@" 2>&1 || true
        echo
    } | tee -a "$evidencia"
}

: > "$evidencia"
echo "# Apagado del clúster, $(date -u '+%Y-%m-%d %H:%M:%S UTC')" >> "$evidencia"
echo >> "$evidencia"

echo "Liberando los recursos de Kubernetes, incluido el disco del PVC..."
kubectl delete -f deploy/nube/ --ignore-not-found --wait=true || true

registrar gcloud container clusters delete "$cluster" \
    --project="$proyecto" --location="$ubicacion" --quiet

echo "## Comprobación: lo que sigue debe salir vacío" >> "$evidencia"
echo >> "$evidencia"
registrar gcloud container clusters list --project="$proyecto"
registrar gcloud compute instances list --project="$proyecto"
registrar gcloud compute disks list --project="$proyecto"

echo
echo "Evidencia en $evidencia. Si la lista de discos no salió vacía, hay que"
echo "borrarlos a mano con: gcloud compute disks delete <nombre> --zone <zona>"
