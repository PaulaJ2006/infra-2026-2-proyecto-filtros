#!/usr/bin/env bash
# Mide el throughput en GKE con 1 y 3 réplicas; evidencia en mediciones/nube/.
# Requiere el servicio desplegado y kubectl apuntando al clúster.
deployment="${DEPLOYMENT:-trabajador}"
job="${JOB:-despachador}"
manifiesto_job="${MANIFIESTO_JOB:-deploy/nube/despachador-job.yaml}"
replicas_manifiesto="${REPLICAS_MANIFIESTO:-3}"
set -euo pipefail

cd "$(dirname "$0")/../.."
evidencia="mediciones/nube"
mkdir -p "$evidencia"

registrar() {
    local archivo="$1"
    shift
    {
        echo "\$ $*"
        "$@" 2>&1 || true
        echo
    } | tee -a "$archivo"
}

estado="$evidencia/estado-cluster.txt"
: > "$estado"
echo "# Estado del clúster, $(date -u '+%Y-%m-%d %H:%M:%S UTC')" >> "$estado"
registrar "$estado" kubectl get nodes -o wide
registrar "$estado" kubectl get deployment,service,configmap,pvc,job -o wide
registrar "$estado" kubectl describe deployment "$deployment"

# El manifiesto del Job trae la imagen como REGISTRO/despachador:ETIQUETA, y
# solo el flujo de Actions sustituye esas marcas. Se toman de la imagen que el
# flujo desplegó en el trabajador, para que el despachador sea del mismo commit.
imagen_trabajador=$(kubectl get deployment "$deployment" \
    -o jsonpath='{.spec.template.spec.containers[0].image}')
registro="${imagen_trabajador%/*}"
etiqueta="${imagen_trabajador##*:}"
if [ "$registro" = "REGISTRO" ] || [ "$etiqueta" = "ETIQUETA" ] || [ -z "$etiqueta" ]; then
    echo "el trabajador no tiene una imagen publicada ($imagen_trabajador):" >&2
    echo "primero hay que desplegar con el flujo de Actions" >&2
    exit 1
fi
echo "Imagen del despachador: $registro/despachador:$etiqueta" | tee -a "$estado"
job_con_imagen="$(mktemp)"
trap 'rm -f "$job_con_imagen"' EXIT
sed -e "s|REGISTRO|${registro}|g" -e "s|ETIQUETA|${etiqueta}|g" \
    "$manifiesto_job" > "$job_con_imagen"

for replicas in 1 3; do
    corrida="$evidencia/medicion-${replicas}-replicas.txt"
    : > "$corrida"
    echo "# Lote con $replicas réplica(s), $(date -u '+%Y-%m-%d %H:%M:%S UTC')" >> "$corrida"

    kubectl scale deployment "$deployment" --replicas="$replicas"
    kubectl rollout status deployment "$deployment" --timeout=300s
    registrar "$corrida" kubectl get pods -l "app=$deployment" -o wide

    # Un Job terminado no se reinicia: se recrea.
    kubectl delete job "$job" --ignore-not-found --wait=true
    kubectl set env --local -f "$job_con_imagen" -o yaml \
        TRABAJADORES="$replicas" ENTORNO=gke \
        | kubectl apply -f -
    kubectl wait --for=condition=complete "job/$job" --timeout=1800s

    registrar "$corrida" kubectl get job "$job" -o wide
    registrar "$corrida" kubectl logs "job/$job"
    # Tiempos del Job según Kubernetes, para contrastar.
    registrar "$corrida" kubectl get job "$job" \
        -o jsonpath='{"inicio: "}{.status.startTime}{"\nfin:    "}{.status.completionTime}{"\n"}'
done

echo "Dejando $replicas_manifiesto réplicas, como en los manifiestos..."
kubectl scale deployment "$deployment" --replicas="$replicas_manifiesto"
kubectl rollout status deployment "$deployment" --timeout=300s

echo
echo "Evidencia en $evidencia/. La cifra de throughput de cada corrida está en"
echo "los logs del despachador, dentro de medicion-*-replicas.txt."
