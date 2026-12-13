# Despliegue

<!--
  Este archivo contiene solo las secciones de la Persona 2. Los títulos de nivel 2
  son los mismos que usa la rama `despliegue`, para que al juntar los dos
  archivos cada bloque vaya bajo su título.
-->

## 3. Kubernetes en GKE

### El Job del despachador y el PersistentVolumeClaim

Dos manifiestos en `deploy/nube/`:
[`despachador-job.yaml`](../deploy/nube/despachador-job.yaml) y
[`lote-pvc.yaml`](../deploy/nube/lote-pvc.yaml). Los nombres no son libres: son
los que ya esperan `deploy/nube/medir.sh` (Job `despachador`, archivo
`despachador-job.yaml`, Service `trabajador`) y `apagar.sh`, que borra todo lo
que haya en `deploy/nube/`.

**Por qué un Job.** El despachador no es un servicio que deba estar siempre
arriba: es una tarea con principio y fin (leer el lote, repartirlo, escribir el
resultado y salir). Un Deployment lo reiniciaría al terminar. El Job lo da por
cumplido y deja el pod completado con sus logs, que es de donde `medir.sh`
saca el throughput.

**Por qué un PersistentVolumeClaim y no un `emptyDir`.** El lote son 64
imágenes de 1024x1024 (unos 200 MB de entrada) que el despachador genera la
primera vez que arranca. `medir.sh` corre el Job una vez por cada número de
réplicas. Con un `emptyDir` el lote se regeneraría en cada corrida; con el PVC
se genera una vez y las dos mediciones parten del mismo lote. Además las
salidas quedan en disco después de que el Job termina. Solo lo monta el
despachador: los trabajadores reciben y devuelven las imágenes por HTTP, y por
eso se replican sin coordinación.

| Decisión | Por qué |
|---|---|
| `kind: Job`, `restartPolicy: Never` | Es una tarea que termina. `Never` deja el pod fallido en pie para leer sus logs. |
| `backoffLimit: 0` | Un reintento repetiría el lote entero y mezclaría dos corridas en una sola medición. Es mejor que la falla se vea. |
| `activeDeadlineSeconds: 1500` | Corta por debajo de los 1800 s que espera `medir.sh`, para que sea Kubernetes quien diga por qué terminó y no el tiempo de espera de `kubectl`. |
| Sin `ttlSecondsAfterFinished` | `medir.sh` lee los logs y las fechas del Job después de que termina; no deben desaparecer antes. |
| `fsGroup: 2000` en el pod | El disco llega montado con dueño root. La imagen le da `/datos` al usuario `despachador`, pero eso solo funciona con un volumen de Docker, que copia esos permisos. Kubernetes monta el disco encima y se pierden. `fsGroup` hace el volumen escribible para ese grupo. |
| PVC `ReadWriteOnce`, 2 Gi, sin `storageClassName` | Un solo despachador, en un solo nodo. `ReadWriteMany` pediría un sistema de archivos de red que cuesta más y no hace falta. Entrada de ~200 MB, salida de ~65 MB y holgura. La clase por defecto en GKE es un disco persistente de Compute Engine. |
| `emptyDir` en `/mediciones` | El despachador escribe `servicio.csv` ahí. En Compose es la carpeta del repositorio; en el clúster no hay repositorio, y la cifra se lee de los logs. |
| `requests` de 100m y 128 Mi, `limits` de 500m y 512 Mi | El despachador casi no calcula: lee archivos y espera la red con ocho hilos. Pide poco para caber junto a los trabajadores. |
| Variables `TRABAJADORES` y `ENTORNO` dentro del manifiesto | `medir.sh` las cambia con `kubectl set env --local` antes de crear el Job; el despachador no puede saber cuántas réplicas hay y solo las usa para escribir su reporte. |

**El disco cobra mientras exista.** Es un disco persistente de Compute Engine y
se factura aunque no haya ningún pod. Por eso `apagar.sh` borra los recursos
de Kubernetes, y con ellos el PVC, antes de borrar el clúster.

**Qué se comprobó y qué no.** Los dos YAML son válidos, y la orden exacta de
`medir.sh` (`kubectl set env --local ... TRABAJADORES=1 ENTORNO=gke`) produce
el Job con esos valores. **No se aplicaron a un clúster**: el esquema contra
Kubernetes real y el arranque del pod quedan sin comprobar.

<!-- PENDIENTE (Persona 2): salida de `kubectl get job,pvc` y `kubectl describe job despachador` cuando exista el clúster. -->

**Tres puntos a vigilar**

1. **Un Job no se puede aplicar dos veces.** La plantilla de pod de un Job no
   se puede modificar con `kubectl apply`. Si el flujo de despliegue hace
   `kubectl apply -f deploy/nube/` en cada push, el segundo fallará con
   `field is immutable`. Hay que borrar el Job antes de aplicar, o dejarlo fuera
   de ese `apply`.
2. **El Service reparte por conexión, no por petición.** Un Service de tipo
   ClusterIP balancea cuando se abre una conexión TCP. El trabajador mantiene
   la conexión abierta entre peticiones (HTTP/1.1), así que si el despachador
   reutiliza pocas conexiones, casi todo el lote puede caer en una sola
   réplica y la medición con 3 réplicas no mostraría el escalado. Con
   `CONCURRENCIA=8`, el despachador abre hasta ocho conexiones y se reparten
   al azar entre los pods; si usa una sola sesión reutilizada, no.
3. **La imagen lleva dos marcas**, `REGISTRO` y `ETIQUETA`, que el flujo de
   despliegue sustituye por el registro de Artifact Registry y el hash del
   commit:
   `sed -e "s|REGISTRO|$REGISTRO|" -e "s|ETIQUETA|$GITHUB_SHA|" despachador-job.yaml`.

## 4. Despliegue automatizado con GitHub Actions

### Compilar, probar y construir las imágenes

[`probar.yml`](../.github/workflows/probar.yml) es un flujo aparte de
`desplegar.yml`. No publica nada y no necesita secretos: dice si lo que se
subió funciona. Corre en cada push y se puede llamar desde `desplegar.yml`
(`workflow_call`) para exigirlo antes de publicar:

```yaml
jobs:
  probar:
    uses: ./.github/workflows/probar.yml
  publicar:
    needs: probar
```

Tiene dos jobs; el segundo espera al primero.

| Job | Paso | Qué atrapa |
|---|---|---|
| `probar` | Compilar con `-Wall -Wextra -Werror` | Cualquier aviso del compilador rompe el flujo. El enunciado pide `-Wall -Wextra`, y un aviso que nadie lee es un aviso que se queda. |
| `probar` | `make test` | La salida de cada filtro contra la esperada, y paralelo contra secuencial con 1 y 8 hilos |
| `probar` | `python -m unittest trabajador/test_app.py` | La capa HTTP contra el motor compilado: salida idéntica, 400, 413, conexión reutilizada, peticiones simultáneas, y `/readyz` con un binario corrupto, que no es el motor, que falla al cargar o que se cuelga |
| `imagenes` | `docker build` del trabajador y del despachador, con la raíz como contexto | Que las imágenes se construyen. La del trabajador vuelve a correr `make pruebas` dentro. |
| `imagenes` | [`prueba_contenedor.sh`](../trabajador/prueba_contenedor.sh) | Lo que solo existe dentro del contenedor, ver abajo |

**La prueba del contenedor** arranca la imagen del trabajador, le manda una
imagen de verdad y comprueba: que `/readyz` responde, que `gris` devuelve un
PGM con las cabeceras `X-Tiempo-Ms` y `X-Hilos`, que `X-Hilos` vale lo que se
le pasó por `OMP_NUM_THREADS`, que un filtro desconocido y `sobel` sobre color
dan 400, que **una imagen arrancada con un motor que no responde deja `/readyz`
en 503** mientras el proceso sigue vivo, y que **SIGTERM detiene el proceso con
código 0 en menos de 10 s**.

`/readyz` no se conforma con que el binario exista y sea ejecutable: lo corre
sin argumentos y exige lo que el motor contesta (su uso en `stderr` y código
2). Cuesta unos 2 ms y tiene un tiempo de espera de 2 s. Así, un binario
corrupto, o al que le falta `libgomp`, existe y es ejecutable pero no pasa la
sonda, y Kubernetes no le manda tráfico.
Esto último importa en Kubernetes, que detiene los pods con SIGTERM: el
proceso 1 de Python lo ignora si no tiene manejador, y el pod esperaría el
periodo de gracia entero (30 s) para terminar muerto con SIGKILL, código 137.
El trabajador instala su propio manejador, y esta prueba es la que lo vigila.

Dos decisiones de diseño:

- **Se salta la construcción de imágenes si faltan los Dockerfile**, con un
  `warning` visible en la corrida, en lugar de fallar. Existen en otra rama y,
  hasta que se junten, compilar y probar siguen corriendo igual.
- **`make test`** es un alias de `make pruebas`, que ya usaba el Dockerfile.

**Qué se comprobó.** Los pasos se reprodujeron en local: el motor compila con
`-Werror` sin un solo aviso, pasan `make test` y las 15 pruebas del
trabajador, se construyen las dos imágenes y la prueba del contenedor pasa sus
doce comprobaciones. **El flujo no se ha ejecutado todavía en GitHub Actions.**

<!-- PENDIENTE (Persona 2): enlace a la primera corrida en verde de `probar` en GitHub Actions. -->
