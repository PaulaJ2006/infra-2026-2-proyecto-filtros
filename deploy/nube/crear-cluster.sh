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


# Los proyectos nuevos de la organización no traen la red "default", y GKE la
# pide por defecto. Se crea en modo automático (una subred por región).
if ! gcloud compute networks describe default --project="$proyecto" > /dev/null 2>&1; then
    gcloud compute networks create default \
        --project="$proyecto" \
        --subnet-mode=auto
fi


# Los proyectos de la organización prohíben las IP externas en las máquinas
# (constraints/compute.vmExternalIpAccess), así que los nodos se crean sin IP
# externa (clúster privado). Llegan a Artifact Registry y a las APIs de Google
# por el acceso privado a Google, que se activa en la subred.
gcloud compute networks subnets update default \
    --project="$proyecto" \
    --region="$region" \
    --enable-private-ip-google-access

gcloud container clusters create "$cluster" \
    --project="$proyecto" \
    --location="$zona" \
    --machine-type="$tipo" \
    --num-nodes="$nodos" \
    --disk-size=50 \
    --enable-ip-alias \
    --enable-private-nodes \
    --master-ipv4-cidr=172.16.0.0/28 \
    --enable-master-authorized-networks \
    --master-authorized-networks=0.0.0.0/0

gcloud container clusters get-credentials "$cluster" --project="$proyecto" --location="$zona"

{
    echo "\$ gcloud container clusters list"
    gcloud container clusters list --project="$proyecto"
    echo
    echo "\$ kubectl get nodes -o wide"
    kubectl get nodes -o wide
} 2>&1 | tee -a "$evidencia"