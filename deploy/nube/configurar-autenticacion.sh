#!/usr/bin/env bash
# Configura la federación de identidades de carga de trabajo (Workload
# Identity Federation) para que el flujo de GitHub Actions se autentique en
# Google Cloud sin ninguna llave guardada.
#
#   bash deploy/nube/configurar-autenticacion.sh <id-del-proyecto> [dueño/repositorio]
#
# Se corre una sola vez, desde una terminal con `gcloud auth login` hecho. Se
# puede repetir sin daño: lo que ya existe no se vuelve a crear.
#
# Qué queda creado:
#   1. Un pool de identidades y un proveedor OIDC que confía en los tokens que
#      GitHub emite, pero solo para este repositorio y la rama main.
#   2. Una cuenta de servicio, github-desplegar, que el flujo puede suplantar.
#   3. Los permisos mínimos de esa cuenta: publicar imágenes en Artifact
#      Registry y aplicar manifiestos en GKE.
#
# Al final imprime los dos valores que van a los secretos del repositorio.
# Ninguno de los dos es una credencial: sin un token de GitHub Actions de este
# repositorio no sirven para nada.
set -euo pipefail

if [ $# -lt 1 ]; then
    echo "uso: bash deploy/nube/configurar-autenticacion.sh <id-del-proyecto> [dueño/repositorio]" >&2
    exit 2
fi

proyecto="$1"
# Si no se pasa el repositorio, sale del remoto origin. Sirve para
# git@github.com:dueño/repo.git, https://github.com/dueño/repo.git y alias de
# SSH como git@github-alias:dueño/repo.git: se queda con las dos últimas partes.
repositorio="${2:-$(git remote get-url origin | sed -E 's#\.git$##; s#^.*[:/]([^/:]+/[^/:]+)$#\1#')}"
pool="github"
proveedor="github"
cuenta="github-desplegar"
correo="$cuenta@$proyecto.iam.gserviceaccount.com"

echo "proyecto:    $proyecto"
echo "repositorio: $repositorio"
echo

gcloud config set project "$proyecto" > /dev/null
numero=$(gcloud projects describe "$proyecto" --format='value(projectNumber)')

echo "Habilitando las APIs..."
gcloud services enable \
    iam.googleapis.com \
    iamcredentials.googleapis.com \
    sts.googleapis.com \
    artifactregistry.googleapis.com \
    container.googleapis.com

echo "Pool de identidades..."
if ! gcloud iam workload-identity-pools describe "$pool" --location=global > /dev/null 2>&1; then
    gcloud iam workload-identity-pools create "$pool" \
        --location=global \
        --display-name="GitHub Actions"
fi

echo "Proveedor OIDC de GitHub..."
# La condición es la que limita quién puede usar el proveedor: sin ella,
# cualquier repositorio de GitHub podría presentar un token válido.
if ! gcloud iam workload-identity-pools providers describe "$proveedor" \
        --location=global --workload-identity-pool="$pool" > /dev/null 2>&1; then
    gcloud iam workload-identity-pools providers create-oidc "$proveedor" \
        --location=global \
        --workload-identity-pool="$pool" \
        --display-name="GitHub" \
        --issuer-uri="https://token.actions.githubusercontent.com" \
        --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.ref=assertion.ref" \
        --attribute-condition="assertion.repository == '$repositorio' && assertion.ref == 'refs/heads/main'"
fi

echo "Cuenta de servicio..."
if ! gcloud iam service-accounts describe "$correo" > /dev/null 2>&1; then
    gcloud iam service-accounts create "$cuenta" \
        --display-name="Despliegue desde GitHub Actions"
fi

echo "Permisos de la cuenta de servicio..."
# artifactregistry.writer: publicar las imágenes. Va sobre el proyecto y no
# sobre el repositorio de Artifact Registry porque ese repositorio puede no
# existir todavía cuando se corre este script.
# container.developer: aplicar manifiestos y esperar el rollout. No permite
# crear ni borrar el clúster.
for rol in roles/artifactregistry.writer roles/container.developer; do
    gcloud projects add-iam-policy-binding "$proyecto" \
        --member="serviceAccount:$correo" \
        --role="$rol" \
        --condition=None > /dev/null
done

echo "Permiso del repositorio para suplantar la cuenta..."
gcloud iam service-accounts add-iam-policy-binding "$correo" \
    --role="roles/iam.workloadIdentityUser" \
    --member="principalSet://iam.googleapis.com/projects/$numero/locations/global/workloadIdentityPools/$pool/attribute.repository/$repositorio" \
    > /dev/null

echo
echo "Listo. Agregar en GitHub, Settings > Secrets and variables > Actions:"
echo
echo "  Secretos:"
echo "    WIF_PROVIDER = projects/$numero/locations/global/workloadIdentityPools/$pool/providers/$proveedor"
echo "    GCP_SA       = $correo"
echo
echo "  Variables:"
echo "    GCP_PROJECT  = $proyecto"
echo "    GCP_REGION   = (la región del clúster y del registro, p. ej. us-central1)"
echo "    AR_REPO      = (el nombre del repositorio de Artifact Registry)"
