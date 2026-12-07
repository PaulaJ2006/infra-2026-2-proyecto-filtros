#!/usr/bin/env bash
# Mide el throughput del lote en GKE con 1 y con 3 réplicas del trabajador y
# guarda la evidencia de kubectl en mediciones/nube/.
#
#   bash deploy/nube/medir.sh
#
# Supone que el flujo de Actions ya desplegó el servicio y que kubectl apunta
# al clúster (gcloud container clusters get-credentials ...). No despliega
# nada: solo cambia el número de réplicas, corre el Job del despachador y al
# final deja las réplicas como dicen los manifiestos.
#
# Los nombres salen de los manifiestos; si cambian, se ajustan aquí:
deployment="${DEPLOYMENT:-trabajador}"
job="${JOB:-despachador}"
manifiesto_job="${MANIFIESTO_JOB:-deploy/nube/despachador-job.yaml}"
replicas_manifiesto="${REPLICAS_MANIFIESTO:-3}"
set -euo pipefail

cd "$(dirname "$0")/../.."
evidencia="mediciones/nube"
mkdir -p "$evidencia"

registrar() {
    # Corre una orden, la deja en el archivo con su encabezado y la muestra.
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

for replicas in 1 3; do
    corrida="$evidencia/medicion-${replicas}-replicas.txt"
    : > "$corrida"
    echo "# Lote con $replicas réplica(s), $(date -u '+%Y-%m-%d %H:%M:%S UTC')" >> "$corrida"

    kubectl scale deployment "$deployment" --replicas="$replicas"
    kubectl rollout status deployment "$deployment" --timeout=300s
    registrar "$corrida" kubectl get pods -l "app=$deployment" -o wide

    # Un Job terminado no se vuelve a correr: se borra y se crea de nuevo.
    # TRABAJADORES y ENTORNO solo viajan al reporte de servicio.csv.
    kubectl delete job "$job" --ignore-not-found --wait=true
    kubectl set env --local -f "$manifiesto_job" -o yaml \
        TRABAJADORES="$replicas" ENTORNO=gke \
        | kubectl apply -f -
    kubectl wait --for=condition=complete "job/$job" --timeout=1800s

    registrar "$corrida" kubectl get job "$job" -o wide
    registrar "$corrida" kubectl logs "job/$job"
    # Inicio y fin del Job según Kubernetes, para contrastar con lo que
    # reporta el despachador. Incluye el arranque del contenedor.
    registrar "$corrida" kubectl get job "$job" \
        -o jsonpath='{"inicio: "}{.status.startTime}{"\nfin:    "}{.status.completionTime}{"\n"}'
done

echo "Dejando $replicas_manifiesto réplicas, como en los manifiestos..."
kubectl scale deployment "$deployment" --replicas="$replicas_manifiesto"
kubectl rollout status deployment "$deployment" --timeout=300s

echo
echo "Evidencia en $evidencia/. La cifra de throughput de cada corrida está en"
echo "los logs del despachador, dentro de medicion-*-replicas.txt."
