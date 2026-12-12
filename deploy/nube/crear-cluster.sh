#!/usr/bin/env bash
# Crea el clúster de GKE y deja la evidencia en mediciones/nube/cluster.txt.
#   bash deploy/nube/crear-cluster.sh <id-del-proyecto> <clúster> <zona>
set -euo pipefail

if [ $# -ne 3 ]; then
    echo "uso: bash deploy/nube/crear-cluster.sh <id-del-proyecto> <clúster> <zona>" >&2
    exit 2
fi
proyecto="$1"
cluster="$2"
zona="$3"

tipo="${TIPO_MAQUINA:-e2-standard-4}"  # 4 vCPU, 16 GB RAM
nodos="${NODOS:-3}"  # una máquina por réplica, para que las 3 réplicas no compitan por los mismos núcleos

cd "$(dirname "$0")/../.."
mkdir -p mediciones/nube
evidencia="mediciones/nube/cluster.txt"
echo "# Clúster creado, $(date -u '+%Y-%m-%d %H:%M:%S UTC')" > "$evidencia"

gcloud services enable container.googleapis.com compute.googleapis.com --project="$proyecto"

# Los nodos bajan las imágenes con la cuenta de servicio de Compute Engine:
# necesita permiso de lectura sobre el repositorio.
repo="${REPO:-filtros}"
region="${zona%-*}"   # us-central1-a -> us-central1
numero=$(gcloud projects describe "$proyecto" --format='value(projectNumber)')
cuenta_nodos="${numero}-compute@developer.gserviceaccount.com"

ya_tiene=$(gcloud artifacts repositories get-iam-policy "$repo" \
    --project="$proyecto" --location="$region" \
    --flatten="bindings[].members" \
    --filter="bindings.role:artifactregistry.reader AND bindings.members:${cuenta_nodos}" \
    --format="value(bindings.role)" 2>/dev/null || true)

if [ -z "$ya_tiene" ]; then
    gcloud artifacts repositories add-iam-policy-binding "$repo" \
        --project="$proyecto" \
        --location="$region" \
        --member="serviceAccount:${cuenta_nodos}" \
        --role=roles/artifactregistry.reader \
    || { echo "ERROR: falta que un Propietario dé a ${cuenta_nodos} el rol artifactregistry.reader sobre el repositorio ${repo}. No se crea el clúster." >&2; exit 1; }
fi

gcloud container clusters create "$cluster" \
    --project="$proyecto" \
    --location="$zona" \
    --machine-type="$tipo" \
    --num-nodes="$nodos" \
    --disk-size=50

gcloud container clusters get-credentials "$cluster" --project="$proyecto" --location="$zona"

{
    echo "\$ gcloud container clusters list"
    gcloud container clusters list --project="$proyecto"
    echo
    echo "\$ kubectl get nodes -o wide"
    kubectl get nodes -o wide
} 2>&1 | tee -a "$evidencia"