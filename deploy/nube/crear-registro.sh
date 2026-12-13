#!/usr/bin/env bash
# Crea el repositorio de Artifact Registry con etiquetas inmutables.
#   bash deploy/nube/crear-registro.sh <id-del-proyecto> <región> <repositorio>
set -euo pipefail

if [ $# -ne 3 ]; then
    echo "uso: bash deploy/nube/crear-registro.sh <id-del-proyecto> <región> <repositorio>" >&2
    exit 2
fi
proyecto="$1"
region="$2"
repo="$3"

gcloud services enable artifactregistry.googleapis.com --project="$proyecto"

if ! gcloud artifacts repositories describe "$repo" \
        --project="$proyecto" --location="$region" > /dev/null 2>&1; then
    gcloud artifacts repositories create "$repo" \
        --project="$proyecto" \
        --location="$region" \
        --repository-format=docker \
        --immutable-tags \
        --description="Imagenes del servicio de filtros"
fi

gcloud artifacts repositories describe "$repo" \
    --project="$proyecto" --location="$region"