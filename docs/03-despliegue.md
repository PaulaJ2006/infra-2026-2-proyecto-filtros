# Despliegue

El servicio corre igual en dos entornos: en la máquina local con Docker
Compose y en Google Kubernetes Engine. En los dos, el despachador pide siempre
a `http://trabajador:8000` y la capa de red escoge la réplica, así que el
número de trabajadores es lo único que cambia entre una medición y otra.

```mermaid
flowchart LR
    push["push a main"] --> probar["compilar con -Wall -Wextra<br/>y correr las pruebas"]
    probar --> construir["construir las imágenes<br/>trabajador y despachador"]
    construir --> auth["autenticarse en<br/>Google Cloud"]
    auth --> publicar["publicar en Artifact Registry<br/>con la etiqueta del commit"]
    publicar --> aplicar["aplicar deploy/nube/<br/>y esperar el rollout"]
```

## 1. Los contenedores

Las dos imágenes se construyen con la **raíz del repositorio como contexto**
y no con su carpeta, como sugiere el ejemplo del enunciado
(`docker build ./trabajador`). El motor está en `motor/`, fuera de
`trabajador/`, y Docker no deja copiar archivos que estén fuera del contexto.
Las órdenes quedan así:

```console
$ docker build -f trabajador/Dockerfile -t trabajador .
$ docker build -f despachador/Dockerfile -t despachador .
```

El `.dockerignore` de la raíz deja fuera lo que las imágenes no necesitan
(`.git`, `docs/`, `mediciones/`, los binarios y las imágenes de trabajo), para
que el contexto que se envía al daemon sea pequeño y un cambio en el informe
no invalide la caché de la construcción.

### 1.1. El trabajador

[`trabajador/Dockerfile`](../trabajador/Dockerfile) tiene dos etapas:

1. **`compilador`**: instala `g++` y `make`, copia `motor/` y corre
   `make pruebas`. Compila con los avisos del Makefile (`-Wall -Wextra`) y
   ejecuta las pruebas de corrección, incluida la comparación byte a byte
   entre la salida paralela y la secuencial. Si una prueba falla, la imagen no
   se construye.
2. **La imagen final**: parte de `python:3.12-slim-bookworm`, instala solo
   `libgomp1` (la biblioteca de OpenMP que el motor carga al arrancar) y copia
   el binario ya compilado de la etapa anterior. No lleva el compilador ni el
   código fuente del motor.

Las dos etapas usan la misma distribución, Debian bookworm, a propósito. Un
binario compilado con un `g++` más nuevo que el de la imagen final exige una
versión de `libstdc++` que esa imagen no tiene, y falla al arrancar con un
error de `GLIBCXX`. Compilar sobre la misma base evita ese problema sin
enlazar estáticamente.

El proceso corre con un usuario sin privilegios (`trabajador`) y no como
root. La imagen declara `STOPSIGNAL SIGINT`: Python corre como proceso 1 del
contenedor, y el proceso 1 ignora `SIGTERM` si no tiene manejador, así que
Docker esperaba 10 segundos y terminaba matándolo con `SIGKILL` (código 137).
`SIGINT` sí lo atiende Python por defecto, y el contenedor se detiene en
cuanto se le pide. La variable `MOTOR=/app/motor` le dice a la capa HTTP dónde está el
binario, y `OMP_NUM_THREADS=2` es solo el valor por defecto: lo sobrescriben
Compose y el ConfigMap.

### 1.2. El despachador

[`despachador/Dockerfile`](../despachador/Dockerfile) también tiene dos
etapas, aunque el despachador está escrito en Python. La primera compila
**solo** `generar`, el generador de imágenes del motor.

El lote de 64 imágenes de 1024x1024 ocupa unos 200 MB y no se versiona
(`.gitignore` excluye los `.ppm`). Para que el servicio arranque con una sola
orden, el punto de entrada del contenedor,
[`preparar_lote.sh`](../despachador/preparar_lote.sh), revisa
`/datos/entrada` y, si faltan imágenes, las escribe con `generar` antes de
pasarle el control al despachador. El generador produce siempre el mismo
archivo para el mismo tamaño, así que el lote es idéntico en cualquier
máquina y las mediciones son comparables. La segunda vez que corre, el lote
ya está en el volumen y no se regenera.

`/datos` se crea en la imagen con el usuario `despachador` como dueño. Docker
copia esos permisos al volumen la primera vez que lo monta; sin eso, el
volumen quedaría de root y el despachador no podría escribir.

## 2. Docker Compose

[`deploy/local/docker-compose.yml`](../deploy/local/docker-compose.yml)
levanta el servicio completo. Desde la raíz del repositorio:

```console
$ TRABAJADORES=4 docker compose -f deploy/local/docker-compose.yml up --build \
      --scale trabajador=4 --abort-on-container-exit --exit-code-from despachador
```

`--abort-on-container-exit` baja los trabajadores cuando el despachador
termina el lote, y `--exit-code-from` devuelve su código de salida. Las
decisiones del archivo:

| Decisión | Por qué |
|---|---|
| Sin `container_name` ni `ports` en el trabajador | Con `--scale trabajador=4`, cuatro contenedores no pueden tener el mismo nombre ni publicar el mismo puerto en la máquina. El despachador llega por la red interna de Compose. |
| `URL_TRABAJADOR: http://trabajador:8000` | La resolución de nombres de Compose reparte entre las réplicas. Subir de 1 a 4 trabajadores no cambia una línea del despachador. El reparto es por resolución de nombre, no por petición, así que no sale exactamente parejo: en una prueba con 3 réplicas y 12 imágenes quedó 3, 4 y 5. |
| `limits.cpus: "2"` por trabajador, igual a `OMP_NUM_THREADS` | Cada réplica tiene tantos núcleos como hilos. Sin el límite, el sistema operativo repartiría la máquina como quisiera y la medición no diría cuánta CPU tuvo cada réplica. |
| `healthcheck` sobre `/readyz` y `depends_on: condition: service_healthy` | El despachador no arranca hasta que el motor responde: es la misma comprobación que la sonda de readiness de Kubernetes. |
| El volumen `lote` montado solo en el despachador | Los trabajadores reciben y devuelven las imágenes por HTTP y no tocan disco compartido, y por eso se pueden replicar sin coordinación. |
| `../../mediciones` montado en `/mediciones` | `servicio.csv` queda en el repositorio, listo para versionarse. |
| `TRABAJADORES` como variable | El despachador no puede saber cuántas réplicas hay; el número se le pasa solo para que lo escriba en `servicio.csv`. |

### 2.1. Throughput local
 
**Máquina.** Intel Core i5-1235U (10 núcleos y 12 hilos; híbrido, con 2 núcleos
de rendimiento y 8 de eficiencia), Windows 11 versión 26h2. Docker Desktop
(WSL2) con 12 CPUs y unos 3,9 GB de RAM disponibles. El servidor de SonarQube
estuvo detenido durante la medición.
 
**Método.** El mismo lote de 64 imágenes de 1024x1024, la cadena
`gris,gaussiano,sobel,otsu`, `CONCURRENCIA=8` y 2 hilos de OpenMP por
trabajador, cada uno con un límite de 2 CPU. Para cada número de trabajadores
(1 y 4) se hizo una corrida de calentamiento que se descartó, y después 5
corridas alternando las dos configuraciones, para que cualquier deriva de la
máquina (temperatura, tareas de fondo) les tocara a las dos. El throughput es
$X = 64 / T$ con $T$ la **mediana** de las 5 corridas. Los segundos son los que
mide el despachador, sin incluir la generación del lote. Datos crudos en
[`mediciones/servicio.csv`](../mediciones/servicio.csv).
 
| Trabajadores | Las 5 corridas (s) | Mediana (s) | Imágenes/s |
|---|---|---|---|
| 1 | 4,80 · 5,09 · 5,45 · 5,61 · 5,71 | 5,45 | **11,74** |
| 4 | 0,98 · 1,06 · 1,08 · 1,26 · 1,41 | 1,08 | **59,01** |
 
Con 4 trabajadores el throughput es 5,02 veces el de 1, es decir, una
eficiencia $E = 5{,}02 / 4 \approx 1{,}26$. Una eficiencia mayor que 1 no
significa que el sistema escale mejor que lo ideal; significa que **la
configuración de un trabajador está penalizada**, y el despachador reporta el
motivo en el tiempo medio del motor (cabecera `X-Tiempo-Ms`), tomado de la
última ronda de cada configuración. Con la ley de Little, $R = N / X$, con
$N = 8$ peticiones en vuelo:
 
| Trabajadores | En vuelo por trabajador | Tiempo medio del motor (ms) | Tiempo por petición (ms) | Resto (ms) |
|---|---|---|---|---|
| 1 | 8 | 457 | 701 | 244 |
| 4 | 2 | 82 | 158 | 76 |
 
- **Con un trabajador, el motor compite consigo mismo.** Ocho peticiones llegan
  a la vez a un contenedor limitado a 2 CPU, y cada una lanza el motor con 2
  hilos: unos 16 hilos para 2 núcleos. Cada imagen tarda 457 ms. Con 4
  trabajadores quedan 2 peticiones por contenedor y el motor baja a 82 ms, 5,6
  veces menos. Como el tiempo del motor baja más que el número de trabajadores
  sube, el speedup sale superlineal.
- **Por qué sale tan caro compartir.** La explicación probable es la
  sobresuscripción: los hilos de OpenMP esperan unos a otros en las barreras
  del motor, y cuando hay más hilos que núcleos esa espera consume CPU que no
  avanza el trabajo, además de que el límite de CPU del contenedor frena a los
  hilos. **No se midió** (no se corrió el motor solo y sin contención en esta
  máquina, ni se usó `perf`), así que es una hipótesis coherente con los
  números y no una prueba.
- **La comparación justa es contra el mismo trabajo.** Lo que dice la tabla es
  que, con 8 peticiones simultáneas, repartirlas entre 4 contenedores rinde 5
  veces más que apilarlas en uno. No dice que cada CPU extra valga más de lo
  normal.
 
**Límites de la medición.** Una sola máquina, cuyos cuatro "trabajadores"
comparten los mismos 12 hilos (los 4 contenedores piden 8 de ellos, y quedan
4 para el despachador, Docker y el sistema), no son cuatro máquinas. Con 4
trabajadores el lote dura cerca de 1 s, y por eso las corridas se dispersan
más (de 0,98 a 1,41 s, contra 4,80 a 5,71 s con uno). La CPU híbrida puede
poner un hilo en un núcleo de eficiencia o en uno de rendimiento, y no se
controló. Por eso se reporta la mediana y se muestran las 5 corridas.
 
**Reproducir**, desde la raíz del repositorio (PowerShell):
 
```powershell
$c = "deploy/local/docker-compose.yml"
foreach ($n in 1,4) {                       # calentamiento
  $env:TRABAJADORES = $n
  docker compose -f $c up --scale trabajador=$n --abort-on-container-exit --exit-code-from despachador *> $null
  docker compose -f $c down *> $null
}
Remove-Item mediciones\servicio.csv -ErrorAction SilentlyContinue
1..5 | ForEach-Object {                     # 5 rondas alternadas
  foreach ($n in 1,4) {
    $env:TRABAJADORES = $n
    docker compose -f $c up --scale trabajador=$n --abort-on-container-exit --exit-code-from despachador *> "log-$n.txt"
    docker compose -f $c down *> $null
  }
}
```

## 3. Kubernetes en GKE

### Artifact Registry

Las imágenes se publican en un repositorio de Artifact Registry que crea el
script [`crear-registro.sh`](../deploy/nube/crear-registro.sh), y no la consola web, para que quede reproducible:

```console
$ bash deploy/nube/crear-registro.sh infra-filtros-proyecto-2026 us-central1 filtros
```

El repositorio es de formato Docker, está en `us-central1` y tiene **etiquetas inmutables** (`immutableTags: true` en la salida):

```text
dockerConfig:
  immutableTags: true
format: DOCKER
mode: STANDARD_REPOSITORY
name: projects/infra-filtros-proyecto-2026/locations/us-central1/repositories/filtros
registryUri: us-central1-docker.pkg.dev/infra-filtros-proyecto-2026/filtros
```

Las etiquetas del repositorio son inmutables: una vez publicada, una etiqueta no se puede cambiar. Esto importa porque con una etiqueta como latest, un pod que se reinicia podría descargar una versión más nueva de la imagen sin que nadie lo haya desplegado, y el YAML no cambiaría, así que kubectl apply no actualiza los pods existentes. Con el hash del commit como etiqueta, cada imagen se identifica por el hash del commit que la construyó, y desde un pod en ejecución se puede llegar al commit exacto. El costo es que si se vuelve a ejecutar el flujo con el mismo commit, el push es rechazado, porque la etiqueta ya existe; la solución es hacer un commit nuevo.

### El clúster

El clúster lo crea [`crear-cluster.sh`](../deploy/nube/crear-cluster.sh) y no
la consola web, para que quede reproducible:

```console
$ bash deploy/nube/crear-cluster.sh infra-filtros-proyecto-2026 filtros-gke us-central1-a
```

| Decisión | Valor | Por qué |
|---|---|---|
| Nodos | 3 máquinas `e2-standard-4` (4 vCPU, 16 GB), zona `us-central1-a` | Cada trabajador pide 1 CPU y puede llegar a 2. Con una máquina por réplica, las tres no compiten por los mismos núcleos, que es lo que se quiere medir. Kubernetes no obliga a repartirlas así, pero en la corrida cada pod quedó en un nodo distinto ([`service-endpoints.txt`](../mediciones/nube/service-endpoints.txt) y [`estado-cluster.txt`](../mediciones/nube/estado-cluster.txt)). |
| Cuota | Sobra | Antes de crearlo se revisó: `CPUS` 200, `E2_CPUS` 24 y `CPUS_ALL_REGIONS` 24, con 0 en uso. Los 3 nodos necesitan 12. |
| Disco de cada nodo | 50 GB | Lo suficiente para las imágenes. El valor por defecto es de 100 GB. |

**Lo que hubo que resolver.** Hubo 4 obstáculos y todos venían de la organización y no del código:

1. **El proyecto no tenía la red `default`.** GKE la pide por defecto, y el
   error fue `Project has no network named "default"`. Se creó con
   `gcloud compute networks create default --subnet-mode=auto`, y ese paso
   quedó en el script.
2. **La organización prohíbe las IP externas en las máquinas**
   (`constraints/compute.vmExternalIpAccess`), y las tres máquinas se rechazaron
   al arrancar. Se creó un **clúster privado**: nodos sin IP externa
   (`--enable-private-nodes`) y acceso privado a Google en la subred, para que
   los nodos sigan llegando a Artifact Registry.
3. **`kubectl` no llegaba al clúster** (`i/o timeout`). Un clúster privado
   trae las *redes autorizadas* activadas y con una lista vacía, y con la lista
   vacía nadie llega a la API. Se resolvió con
   `--master-authorized-networks=0.0.0.0/0`. **Es una decisión con un costo:**
   la API queda abierta a cualquier IP, y la protege solo la autenticación de
   Google. Se eligió así porque las máquinas de GitHub Actions cambian de IP en
   cada corrida y tienen que llegar a la API para aplicar los manifiestos. En
   un proyecto real se usaría una lista de rangos o un acceso privado.
4. **El permiso del registro.** Los nodos bajan las imágenes con la cuenta de
   servicio de Compute Engine, que no tenía ningún rol en el proyecto. La
   cuenta del script no puede cambiar permisos del repositorio, así que el
   Propietario del proyecto dio `roles/artifactregistry.reader`. El script
   comprueba primero si ya está dado, y si falta se detiene con un mensaje
   claro **antes** de crear nada que cobre.

**Qué se comprobó y qué no.** El clúster que se midió se creó con el script en
una versión intermedia, más dos arreglos hechos a mano: la red `default` y las
redes autorizadas, que después se pasaron al script. **La versión final del
script no se ejecutó completa desde cero**, porque cada ejecución cuesta
crédito y la entrega era ese mismo día. El clúster estuvo encendido algo menos
de una hora. Evidencia en [`cluster.txt`](../mediciones/nube/cluster.txt)
(creación) y [`apagado.txt`](../mediciones/nube/apagado.txt) (clústeres,
máquinas y discos, vacíos).

### Manifiestos del trabajador
 
Tres archivos en `deploy/nube/` declaran lo que el trabajador necesita en el
clúster:
 
| Archivo | Qué declara |
|---|---|
| [`configmap.yaml`](../deploy/nube/configmap.yaml) | `OMP_NUM_THREADS`, la cadena de filtros por defecto y la concurrencia del despachador |
| [`trabajador-deployment.yaml`](../deploy/nube/trabajador-deployment.yaml) | Tres réplicas del trabajador, sondas, requests y limits |
| [`trabajador-service.yaml`](../deploy/nube/trabajador-service.yaml) | Un Service `ClusterIP` llamado `trabajador` en el puerto 8000 |
 
**ConfigMap.** Los ajustes viven fuera de las imágenes, de modo que cambiar los
hilos o la cadena de filtros no obliga a reconstruir nada. El trabajador lee
`OMP_NUM_THREADS` con `configMapKeyRef`; el despachador lee `FILTROS` y
`CONCURRENCIA` del mismo ConfigMap.
 
**Deployment.** Mantiene tres réplicas iguales. La estrategia de actualización
usa `maxUnavailable: 0` y `maxSurge: 1`: se levanta una réplica nueva y solo
cuando está lista se retira una vieja, así que siempre hay tres atendiendo.
 
**Requests y limits.** El *request* es lo que el planificador reserva al decidir
en qué nodo cabe la réplica; el *limit* es lo máximo que puede usar.
 
| Recurso | Request | Limit | Justificación |
|---|---|---|---|
| CPU | 1 | 2 | El motor corre con 2 hilos de OpenMP. Con un límite menor, Kubernetes frenaría los hilos (*throttling*) y las mediciones saldrían falsas. El request de 1 deja que las réplicas quepan en nodos de 4 vCPU junto al resto de pods del sistema. |
| Memoria | 256 Mi | 512 Mi | Una petición en vuelo guarda la imagen de entrada (~3 MB), un archivo temporal, el proceso del motor con su imagen intermedia en `double` y la salida. Con ocho peticiones simultáneas sobre una sola réplica se estimaron unos 250-300 MB. |
| Disco temporal | 256 Mi | 1 Gi | El trabajador escribe en `/tmp` la imagen que recibe y la que devuelve, unos 4 MB por petición. |
 
**Las cifras de memoria y disco son estimaciones** hechas a partir del tamaño de
las imágenes. No se verificaron con `kubectl top pods`: el clúster se borró
justo después de las dos mediciones, para cuidar el crédito. Que ninguna réplica
se reiniciara en la corrida (0 reinicios en el resumen de `desplegar`) indica
que el límite de memoria no se alcanzó, pero no dice cuánto sobraba.
 
**Sondas.** *Liveness* consulta `/healthz` y reinicia el contenedor si falla
tres veces seguidas. *Readiness* consulta `/readyz` y, mientras no responda 200,
el Service no le envía peticiones, pero no lo reinicia. Son dos preguntas
distintas: "¿sigues vivo?" y "¿puedes atender ya?". El `timeoutSeconds` de 3 es
holgado porque, con los hilos de OpenMP al límite de CPU, responder tarda más.
 
**Service.** Un `ClusterIP` llamado `trabajador` en el puerto 8000. El
despachador siempre pide a `http://trabajador:8000` y Kubernetes escoge una
réplica lista; es el único reparto de carga del proyecto en el clúster. Solo es alcanzable
desde dentro del clúster, que es lo que hace falta. Es el mismo nombre que en
Compose, así que el despachador no cambia entre los dos entornos.
 
Un Service `ClusterIP` reparte por **conexión TCP**, no por petición. Aquí no es
un problema: el despachador llama a `urllib.request.urlopen` en cada imagen, que
abre una conexión nueva por petición, así que cada una de las 64 peticiones se
reparte por separado.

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
el Job con esos valores. **Qué se comprobó:** Los dos manifiestos se aplicaron en el clúster GKE y el Job corrió completo, con el PVC Bound de 2 Gi. La evidencia está en [job-pvc-pods.txt](../mediciones/nube/job-pvc-pods.txt) y [describe-job.txt](../mediciones/nube/describe-job.txt). Ojo con una cosa: en la medición de 3 réplicas, medir.sh falló con error: no objects passed to apply. kubectl set env --local no imprimió nada porque el manifiesto ya traía TRABAJADORES=3, y esa corrida se lanzó a mano.

**Tres puntos a vigilar**

1. **Un Job no se puede aplicar dos veces.** La plantilla de pod de un Job no
   se puede modificar con `kubectl apply`. Si el flujo de despliegue hace
   `kubectl apply -f deploy/nube/` en cada push, el segundo fallará con
   `field is immutable`. Hay que borrar el Job antes de aplicar, o dejarlo fuera
   de ese `apply`.
2. **El Service reparte por conexión, no por petición.** Un Service ClusterIP balancea cuando se abre una conexión TCP, y el trabajador acepta conexiones persistentes (HTTP/1.1). Aquí no hay problema: el despachador usa urllib.request.urlopen, que envía Connection: close y abre una conexión nueva por imagen, así que cada petición se reparte por separado. Si algún día se cambiara a una sesión con conexiones reutilizadas, cada hilo quedaría pegado a un pod y las 3 réplicas no se aprovecharían.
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

**Se salta la construcción de imágenes si faltan los Dockerfile**, con un warning visible en la corrida, en lugar de fallar. Se dejó de protección. Hoy los dos Dockerfile existen y las imágenes sí se construyen.

**Qué se comprobó.** Los pasos se reprodujeron en local: el motor compila con
`-Werror` sin un solo aviso, pasan `make test` y las 20 pruebas del
trabajador, se construyen las dos imágenes y la prueba del contenedor pasa sus
doce comprobaciones. El flujo se ejecutó en GitHub Actions y quedó en verde, porque desplegar lo llama con needs: probar (corrida enlazada en la sección 4.3).

### 4.1. Autenticación en Google Cloud

El flujo se autentica con **federación de identidades de carga de trabajo**
(Workload Identity Federation). En Google Cloud hay un proveedor de identidad
que confía en los tokens OIDC que GitHub emite para este repositorio, y la
acción `google-github-actions/auth` los cambia por credenciales temporales de
una cuenta de servicio. Se escogió en lugar de la llave de cuenta de servicio
porque no hay ninguna credencial de larga vida que guardar, rotar o filtrar:
el token dura lo que dura la corrida y solo lo puede pedir un flujo de este
repositorio. En los secretos del repositorio quedan únicamente los
identificadores del proveedor y de la cuenta de servicio (`WIF_PROVIDER` y
`GCP_SA`), que no sirven de nada fuera de GitHub Actions.

La configuración se hizo una sola vez, **a mano desde la consola web de
Google Cloud**, siguiendo los mismos pasos que automatiza
[`deploy/nube/configurar-autenticacion.sh`](../deploy/nube/configurar-autenticacion.sh).
El resultado es equivalente al del script, salvo por los identificadores del
pool y del proveedor, que en la consola quedaron con otros nombres:

| Recurso | En el proyecto | Lo que crearía el script |
|---|---|---|
| Pool de identidades | `infra-filtros-proyecto-2026` | `github` |
| Proveedor OIDC | `oliverarb` | `github` |
| Cuenta de servicio | `github-desplegar` | `github-desplegar` |

Por eso el secreto `WIF_PROVIDER` vale
`projects/1047395665849/locations/global/workloadIdentityPools/infra-filtros-proyecto-2026/providers/oliverarb`
y no el valor que imprime el script, y `GCP_SA` vale
`github-desplegar@infra-filtros-proyecto-2026.iam.gserviceaccount.com`. El
script sigue en el repositorio como la forma reproducible de montar lo mismo
en otro proyecto.

El proveedor confía en el emisor `https://token.actions.githubusercontent.com`
y asigna `google.subject`, `attribute.repository` y `attribute.ref` desde el
token. Su condición
(`assertion.repository == 'PaulaJ2006/infra-2026-2-proyecto-filtros' && assertion.ref == 'refs/heads/main'`)
es la que impide que el token de otro repositorio, o de otra rama de este,
obtenga credenciales. El repositorio puede suplantar la cuenta de servicio
gracias a `roles/iam.workloadIdentityUser`, otorgado al conjunto de
identidades del pool filtrado por `attribute.repository`.

La cuenta de servicio solo tiene dos roles en el proyecto:
`artifactregistry.writer` para publicar y `container.developer` para aplicar
manifiestos, que no alcanza para crear ni borrar el clúster. Al crearla desde
la consola se le asignó por error `artifactregistry.editor`, que además deja
borrar imágenes y etiquetas; se cambió por `artifactregistry.writer` para
dejar solo el permiso mínimo.

### 4.2. Publicación con etiqueta inmutable

Cada imagen se publica en Artifact Registry con la etiqueta
`${{ github.sha }}`, el hash del commit que la produjo, y nunca con
`latest`. Así cada despliegue apunta a una imagen que no cambia, y desde un
pod en ejecución se puede llegar al commit exacto que lo construyó. Por qué el
repositorio tiene las etiquetas inmutables, y qué pasa si se vuelve a correr
el flujo sobre el mismo commit, está en
[Artifact Registry](#artifact-registry); aquí va cómo el flujo las usa.

La publicación es el trabajo `publicar` de
[`desplegar.yml`](../.github/workflows/desplegar.yml). Corre con
`needs: probar`, así que **ninguna imagen llega al registro si el motor no
compila sin avisos o falla una prueba**. La dirección del registro no está
escrita en el flujo: se arma con tres variables del repositorio, que no son
secretos porque no dan acceso a nada.

| Variable | Valor |
|---|---|
| `GCP_PROJECT` | `infra-filtros-proyecto-2026` |
| `GCP_REGION` | `us-central1` |
| `AR_REPO` | `filtros` (el repositorio que crea `crear-registro.sh`) |

```yaml
env:
  REGISTRO: ${{ vars.GCP_REGION }}-docker.pkg.dev/${{ vars.GCP_PROJECT }}/${{ vars.AR_REPO }}
```

Con eso las dos imágenes quedan en
`us-central1-docker.pkg.dev/infra-filtros-proyecto-2026/filtros/trabajador:<sha>`
y `.../filtros/despachador:<sha>`. Los pasos, en orden:

| Paso | Qué hace | Por qué así |
|---|---|---|
| Construir las imágenes | `docker build` del trabajador y del despachador, ya con la etiqueta `$REGISTRO/<imagen>:${{ github.sha }}` | Se construye **antes** de autenticarse: si la construcción falla, la corrida termina sin haber pedido credenciales. La raíz es el contexto porque el trabajador copia `motor/` |
| Autenticarse en Google Cloud | `google-github-actions/auth@v2` con `WIF_PROVIDER` y `GCP_SA` | Credenciales temporales por federación de identidades, ver la sección 4.1 |
| Publicar | `gcloud auth configure-docker us-central1-docker.pkg.dev` y `docker push` de las dos imágenes | `configure-docker` deja a Docker usar las credenciales de `gcloud` solo para el dominio del registro |
| Registrar el identificador | Escribe en el resumen de la corrida una tabla con la etiqueta y el **digest** (`sha256:...`) de cada imagen | La etiqueta dice de qué commit sale la imagen; el digest identifica el contenido exacto. Es la evidencia que pide el enunciado sobre la imagen desplegada |

Después, el mismo trabajo sustituye las marcas `REGISTRO` y `ETIQUETA` de los
manifiestos por la dirección del registro y el hash del commit (con `sed`, sobre
una copia en `/tmp/manifiestos`, sin tocar los archivos versionados). Así el
Deployment del trabajador y el Job del despachador siempre usan imágenes del
mismo commit.

### 4.3. Aplicar los manifiestos y esperar el despliegue

Después de publicar, el flujo [`desplegar.yml`](../.github/workflows/desplegar.yml)
conecta `kubectl` al clúster, sustituye las marcas de los manifiestos, los
aplica y espera el despliegue:

1. **Conectar** con `google-github-actions/get-gke-credentials`.
2. **Sustituir** `REGISTRO` y `ETIQUETA` por el registro y el hash del commit
   (`${{ github.sha }}`) en una copia de cada manifiesto.
3. **Quitar** `despachador-job.yaml` de esa copia.
4. **Aplicar** con `kubectl apply` y esperar con
   `kubectl rollout status deployment/trabajador --timeout=300s`.
5. **Dejar** en el resumen de la corrida los pods y sus nodos.

**Por qué la etiqueta va dentro del YAML y no con `kubectl set image`.** El
ejemplo del enunciado hace `set image` y después `apply`, y ese `apply` puede
devolver la imagen a lo que diga el archivo. Si el hash se escribe en el
manifiesto antes de aplicarlo, el archivo y la imagen dicen lo mismo y no hay
nada que revertir.

**Por qué el Job no se aplica en el flujo.** La plantilla de pod de un Job no se
puede modificar con `apply`, así que el segundo despliegue fallaría con
`field is immutable`. Además, correría el lote de 64 imágenes en cada push. El
Job lo crea `medir.sh`, con la imagen que el flujo dejó desplegada.

**Evidencia.** Corrida de [`desplegar`](https://github.com/PaulaJ2006/infra-2026-2-proyecto-filtros/actions/runs/49148259730) en verde.

| Imagen | Etiqueta (hash del commit) | Digest |
|---|---|---|
| trabajador | `1f017e1c8b7baec58bf44b61cf5204c9a231c6b0` | `sha256:ffb3a835695fa56bea9919409969c5e6b9432172197e92b0fcb3bd400bf2713b` |
| despachador | `1f017e1c8b7baec58bf44b61cf5204c9a231c6b0` | `sha256:a905930c7a5147a800c32ba5763d51f11e07496e842192acef62bd85e9272c05` |

![Resumen de la corrida de desplegar: imágenes publicadas con el hash del commit y los tres pods trabajador en Running, cada uno en un nodo distinto](capturas/desplegar-resumen.png)

![Paso "Aplicar los manifiestos": se crean el ConfigMap, el PVC, el Deployment y el Service, y el despliegue termina con "successfully rolled out"](capturas/desplegar-rollout.png)


El resumen de la corrida muestra los tres pods `trabajador` en `Running`, `1/1`,
con 0 reinicios, cada uno en un nodo distinto. Más evidencia del clúster en
[`service-endpoints.txt`](../mediciones/nube/service-endpoints.txt): el Service
`trabajador` es de tipo `ClusterIP` y tiene tres endpoints.

**Qué pasó en la primera corrida.** Falló en el paso de autenticarse
(`invalid_target ... audience`), porque el secreto `WIF_PROVIDER` no tenía la
ruta exacta del proveedor. Como falló **antes** de publicar, ninguna etiqueta
quedó ocupada y se pudo repetir con el mismo commit. Se corrigió guardando de
nuevo el secreto con el valor que devuelve `gcloud iam workload-identity-pools
providers describe`.

**Para que no quede una marca roja.** El flujo ignora los cambios que solo
tocan `docs/`, `mediciones/` y archivos `.md`. Así, subir el informe y la
evidencia con el clúster ya apagado no dispara un despliegue que fallaría.

## 5. Calidad de código con SonarQube

### 5.1. Configuración
 
- **Servidor:** la imagen oficial `sonarqube:community` en un contenedor,
  declarado en
  [`deploy/local/docker-compose.sonar.yml`](../deploy/local/docker-compose.sonar.yml),
  con volúmenes para que el proyecto y el token sobrevivan a un reinicio. Se
  desactiva la comprobación de arranque `vm.max_map_count` de Elasticsearch
  porque Docker Desktop en Windows no siempre trae ese parámetro; solo es
  aceptable en un equipo de desarrollo.
- **Proyecto:** [`sonar-project.properties`](../sonar-project.properties) en la
  raíz, con la clave `infra-filtros`, todo el repositorio como fuente y
  exclusiones para documentación, mediciones e imágenes.
- **Escáner:** la imagen oficial `sonarsource/sonar-scanner-cli`, lanzada contra
  el servidor local.
- **Credenciales:** el token no está en ningún archivo del repositorio; se pasa
  por la variable de entorno `SONAR_TOKEN` al lanzar el escáner.
 
```powershell
docker compose -f deploy/local/docker-compose.sonar.yml up -d
docker run --rm -e SONAR_HOST_URL="http://host.docker.internal:9000" -e SONAR_TOKEN=$env:SONAR_TOKEN -v "${PWD}:/usr/src" sonarsource/sonar-scanner-cli
```
 
### 5.2. Evidencia del análisis
 
![Panel Overview del proyecto antes de las correcciones parte 1](capturas/sonar-overview-antes1.png)

![Panel Overview del proyecto antes de las correcciones parte 2](capturas/sonar-overview-antes2.png)

![Panel Overview del proyecto antes de las correcciones parte 3](capturas/sonar-overview-antes3.png)
 
![Pestaña Issues con los hallazgos de los manifiestos antes de corregir parte 1](capturas/sonar-issues1.png)

![Pestaña Issues con los hallazgos de los manifiestos antes de corregir parte 2](capturas/sonar-issues2.png)
 
El análisis cubrió los archivos de Python y de YAML (los manifiestos de Kubernetes y los de Compose). El motor en C++ no se analizó: según la documentación de SonarSource, el análisis de C/C++ no está disponible en la edición Community. El motor lo validan `-Wall` `-Wextra` `-Werror` y las pruebas del flujo `probar`, no SonarQube.
 
### 5.3. Hallazgos corregidos
 
#### Hallazgo 1: token de la cuenta de servicio montado sin necesidad
 
- **Regla:** *Bind this resource's automounted service account to RBAC or
  disable automounting.* Severidad media. Archivo:
  `deploy/nube/trabajador-deployment.yaml`.
- **Por qué es un problema:** por defecto, Kubernetes monta en cada pod un token
  para hablar con la API del clúster. El trabajador solo recibe imágenes por
  HTTP y nunca usa esa API; si alguien lograra ejecutar código dentro del
  contenedor, tendría una credencial del clúster a mano.
- **Corrección:** se desactiva el montaje.
 
```yaml
# Antes
    spec:
      containers:
        - name: trabajador
 
# Después
    spec:
      automountServiceAccountToken: false
      containers:
        - name: trabajador
```
 
#### Hallazgo 2: sin request ni límite de almacenamiento temporal
 
- **Regla:** *Specify a storage request / limit for this container.* Severidad
  media. Archivo: `deploy/nube/trabajador-deployment.yaml`.
- **Por qué es un problema:** el contenedor tenía límites de CPU y memoria pero
  no de disco temporal. Sin límite, un contenedor descontrolado puede llenar el
  disco del nodo y afectar a los demás pods.
- **Corrección:** se reservan 256 Mi y se limita a 1 Gi de `ephemeral-storage`.
  Con el límite, Kubernetes desaloja solo esa réplica. 
 
```yaml
# Antes
            requests:
              cpu: "1"
              memory: 256Mi
            limits:
              cpu: "2"
              memory: 512Mi
 
# Después
            requests:
              cpu: "1"
              memory: 256Mi
              ephemeral-storage: 256Mi
            limits:
              cpu: "2"
              memory: 512Mi
              ephemeral-storage: 1Gi
```
 
El análisis marcó también dos hallazgos de las mismas reglas (montaje del token y límite de almacenamiento) en `despachador-job.yaml`. No se corrigieron en esta entrega: ese manifiesto es del despachador y no se modificó para Sonar. Lo único que se cambió en el Job fue que lea `FILTROS` y `CONCURRENCIA` del ConfigMap, para que esos valores tengan una sola fuente. No fue un hallazgo de Sonar.

![Pestaña Issues después de relanzar el escáner, sin esos hallazgos: ya no aparecen los hallazgos del Deployment del trabajador](capturas/sonar-issues-despues.png)
 
![Panel Overview después de las correcciones parte 1](capturas/sonar-overview-despues1.png)

![Panel Overview después de las correcciones parte 2](capturas/sonar-overview-despues2.png)

![Panel Overview después de las correcciones parte 3](capturas/sonar-overview-despues3.png)

![Panel Overview después de las correcciones parte 4](capturas/sonar-overview-despues4.png)

## 6. Throughput de los cuatro escenarios

El throughput es el número de imágenes procesadas sobre el tiempo de pared
que tardó el lote completo:

$$
X = \frac{\text{imágenes}}{\text{segundos}}
$$

| Entorno | Trabajadores | Hilos por trabajador | Concurrencia | Imágenes | Segundos | Imágenes/s |
|---|---|---|---|---|---|---|
| Local | 1 | 2 | 8 | 64 | 5,45 | 11,75 |
| Local | 4 | 2 | 8 | 64 | 1,08 | 59,01 |
| GKE | 1 | 2 | 8 | 64 | 6,45 | 9,92 |
| GKE | 3 | 2 | 8 | 64 | 3,90 | 16,43 |

Las filas locales son la **mediana de 5 corridas** (sección 2.1). Las de GKE son
una sola corrida por configuración, y los dos entornos no usan el mismo número
de trabajadores (1 y 4 en local, 1 y 3 en GKE), así que se comparan por la
forma del escalado y no por el valor absoluto.

### 6.1. Medición en GKE

**Montaje.** Clúster `filtros-gke` en `us-central1-a`, con 3 nodos
`e2-standard-4` (4 vCPU y 16 GB cada uno) y GKE 1.36. El trabajador tiene
`requests` de 1 CPU y `limits` de 2 CPU, con `OMP_NUM_THREADS=2`. El
despachador corre como Job con `CONCURRENCIA=8`. Las dos corridas usan las
imágenes del commit `1f017e1c8b7baec58bf44b61cf5204c9a231c6b0`, publicadas
por el flujo de Actions, y el mismo lote de 64 imágenes de 1024x1024 guardado
en el PVC. Las réplicas se cambiaron con `kubectl scale`; el despachador no
cambió.

**Evidencia** en [`mediciones/nube/`](../mediciones/nube/):

| Archivo | Qué muestra |
|---|---|
| [`cluster.txt`](../mediciones/nube/cluster.txt) | El clúster `RUNNING` y sus 3 nodos `Ready` |
| [`medicion-1-replicas.txt`](../mediciones/nube/medicion-1-replicas.txt) | Los pods, el Job `Complete` y su log: `64 imágenes en 6.45 s -> 9.92 imágenes/s` |
| [`medicion-3-replicas.txt`](../mediciones/nube/medicion-3-replicas.txt) | Las 3 réplicas, cada una en un nodo distinto, y el log: `64 imágenes en 3.90 s -> 16.43 imágenes/s` |
| [`service-endpoints.txt`](../mediciones/nube/service-endpoints.txt) | El Service ClusterIP con los 3 pods como endpoints, y el Deployment `3/3` |
| [`job-pvc-pods.txt`](../mediciones/nube/job-pvc-pods.txt), [`describe-job.txt`](../mediciones/nube/describe-job.txt) | El Job, el PVC `Bound` de 2 Gi y los pods |

El archivo de 3 réplicas registra que esa corrida se repitió a mano: el Job
reportado empezó a las 19:06:14 UTC y terminó a las 19:06:33 UTC.

Los segundos son los que mide el despachador: el tiempo de pared desde la
primera petición hasta la última respuesta, con lectura y escritura de los
archivos incluidas. No incluyen la generación del lote, que se hace antes de
empezar a contar. Por eso la duración del Job que muestra `kubectl` (22 s y
19 s) es mayor.

### 6.2. Lectura de las cifras en GKE

Con 3 réplicas el throughput sube de 9,92 a 16,43 imágenes/s: **1,66 veces,
con 3 veces más CPU para los trabajadores**. La eficiencia del escalado
horizontal es

$$
E = \frac{X_3 / X_1}{3} = \frac{16{,}43 / 9{,}92}{3} \approx 0{,}55
$$

El despachador reporta también el tiempo medio del motor, sacado de la
cabecera `X-Tiempo-Ms` de cada respuesta, y ese número explica la mayor parte
de la diferencia:

| Réplicas | Peticiones en vuelo por réplica | Tiempo medio del motor (ms) | Tiempo por petición (ms) | Parte del motor |
|---|---|---|---|---|
| 1 | 8 | 448 | 806 | 56 % |
| 3 | 8 / 3 ≈ 2,7 | 162 | 487 | 33 % |

El tiempo por petición sale de la ley de Little: con $N = 8$ peticiones en
vuelo durante todo el lote, $R = N / X$, es decir, 8 / 9,92 y 8 / 16,43.

- **Con una réplica, el motor compite consigo mismo.** Ocho peticiones llegan
  a la vez a un pod limitado a 2 CPU, y cada una lanza el motor con 2 hilos:
  unos 16 hilos para 2 núcleos. Cada imagen tarda 448 ms, aunque el cálculo
  no cambió. Con 3 réplicas caben unas 2,7 peticiones por pod, y el tiempo
  baja a 162 ms, casi en la misma proporción (448 / 162 ≈ 2,8).
- **Lo que queda fuera del motor no se reduce.** Restando el motor al tiempo
  por petición quedan unos 358 ms con 1 réplica y 325 ms con 3. Ese resto,
  casi igual en las dos corridas, es lo que no escala con las réplicas: ahí
  están mover unos 3 MB de ida y 1 MB de vuelta por imagen, leer y escribir en
  el disco del PVC, el trabajo de Python en el despachador y en el trabajador,
  y la espera en cola. Con 3 réplicas es dos tercios del tiempo de cada
  petición, y por eso 3 veces más CPU dan 1,66 veces más throughput.
- **No se midió cuál de esas partes pesa más.** El despachador tiene un
  límite de 0,5 CPU para atender 8 hilos, y el disco del PVC es un disco
  balanceado de 2 Gi; los dos son sospechosos razonables. Separarlos habría
  pedido otra corrida midiendo la red y el disco por aparte, y el clúster ya
  se había borrado para cuidar el crédito.
- **El reparto entre réplicas no fue verificado imagen por imagen.** El
  Service muestra los 3 pods como endpoints, y la caída del tiempo del motor
  es la que daría un reparto parejo, pero los logs no dicen cuántas imágenes
  atendió cada pod. En Compose, con 3 réplicas y 12 imágenes, quedó 3, 4 y 5.

### 6.3. Comparación local y GKE
 
| Entorno | Trabajadores | Imágenes/s | Escalado contra 1 trabajador | Eficiencia |
|---|---|---|---|---|
| Local | 1 → 4 | 11,75 → 59,01 | 5,02 veces | 1,26 |
| GKE | 1 → 3 | 9,92 → 16,43 | 1,66 veces | 0,55 |
 
Con un trabajador los dos entornos rinden parecido (11,75 y 9,92 imágenes/s):
en ambos el contenedor tiene el mismo límite de 2 CPU y recibe las mismas 8
peticiones. La diferencia aparece al escalar, y viene de la parte que no es el
motor:
 
| Entorno | Trabajadores | Motor (ms) | Por petición (ms) | Resto (ms) |
|---|---|---|---|---|
| Local | 1 | 457 | 701 | 244 |
| Local | 4 | 82 | 158 | 76 |
| GKE | 1 | 448 | 806 | 358 |
| GKE | 3 | 162 | 487 | 325 |
 
(Local, de la última ronda de cada configuración; GKE, de las cifras de la
sección 6.2.)
 
- **El motor se comporta igual en los dos:** con un trabajador tarda unos
  450 ms por la sobresuscripción, y baja a 82 ms (local, 2 peticiones por
  contenedor) y a 162 ms (GKE, 2,7 por pod) al repartir.
- **El resto se comporta distinto.** En local baja de 244 a 76 ms; en GKE se
  queda en unos 340 ms con 1 y con 3 trabajadores. En local el despachador no
  tiene límite de CPU y lee y escribe en un volumen local; en GKE tiene 0,5 CPU
  y escribe en un disco persistente de red. Es coherente con que, en GKE, ese
  resto fijo (despachador o disco) sea lo que frena el escalado, pero como se
  explicó en 6.2 no se midió cuál de los dos pesa más.
- **Por eso el escalado local parece mejor que el de la nube** aunque el
  motor escale igual: el cuello de botella de GKE no es el cómputo.

## 7. Gasto del crédito y apagado del clúster

El clúster se borra con [`deploy/nube/apagar.sh`](../deploy/nube/apagar.sh)
en cuanto termina la medición. El orden importa: el disco del
PersistentVolumeClaim es un disco persistente de Compute Engine, y borrar el
clúster no siempre lo borra. Un disco huérfano sigue cobrando después de que
el clúster desaparece. Por eso el script primero borra los recursos de
Kubernetes para que se libere el disco, después borra el clúster y al final
lista clústeres, máquinas y discos del proyecto, que deben salir vacíos. Esa
salida queda en `mediciones/nube/apagado.txt` y es la evidencia del apagado.

### 7.1. Orden de borrado y evidencia

```console
$ bash deploy/nube/apagar.sh infra-filtros-proyecto-2026 filtros-gke us-central1-a
```

El script hace, en este orden:

1. `kubectl delete -f deploy/nube/ --ignore-not-found --wait=true`: borra el
   Deployment, el Service, el ConfigMap, el Job y el PVC, y espera a que se
   libere el disco.
2. `gcloud container clusters delete filtros-gke --location=us-central1-a --quiet`:
   borra el clúster y sus 3 nodos.
3. Lista clústeres, máquinas y discos del proyecto.

[`mediciones/nube/apagado.txt`](../mediciones/nube/apagado.txt) registra el
borrado a las 19:10 UTC del 13 de diciembre (`Deleted
[.../zones/us-central1-a/clusters/filtros-gke]`) y la comprobación:

```text
$ gcloud container clusters list --project=infra-filtros-proyecto-2026

$ gcloud compute instances list --project=infra-filtros-proyecto-2026
Listed 0 items.

$ gcloud compute disks list --project=infra-filtros-proyecto-2026
Listed 0 items.
```

Sin clústeres, sin máquinas y **sin discos**: el disco del PVC no quedó
huérfano. El paso 1 no aparece en `apagado.txt` porque el script solo
registra los comandos de `gcloud`. Que no quede ningún disco es la evidencia
de que se cumplió.

El clúster estuvo encendido unos 53 minutos: en `cluster.txt` los nodos
tienen 6 minutos de edad a las 18:23 UTC, y se borraron a las 19:10 UTC.

### 7.2. Gasto del crédito

**Al cerrar el informe, el tablero de facturación todavía no mostraba el costo
de la medición.** Se consultó el 13 de diciembre de 2026 a las 15:40 (hora de
Colombia, 20:40 UTC), una hora y media después de borrar el clúster. El
informe «Servicios de este mes» de la cuenta de facturación para educación
marca **USD 0,00** del 1 al 13 de diciembre, con USD 0,00 en ahorros, y el
crédito seguía completo:

![Informe de facturación del 1 al 13 de diciembre de 2026, agrupado por proyecto: USD 0,00 en el periodo y USD 0,00 en ahorros](capturas/facturacion.png)

Que los ahorros también estén en cero dice que el crédito todavía no ha
cubierto ningún cargo: los costos del clúster aún no estaban registrados.
Google Cloud tarda hasta 24 horas en mostrar los costos en sus informes.

<!-- Actualizar con la cifra del tablero si aparece antes del PR final. -->

| Concepto | Valor |
|---|---|
| Gasto según el tablero, al 13 de diciembre a las 20:40 UTC | USD 0,00 (los cargos de la medición aún no aparecían) |
| Crédito | USD 50 por integrante, sin descontar todavía |
| Tiempo encendido del clúster | ~53 min, de las 18:17 a las 19:10 UTC (3 nodos `e2-standard-4`) |
| Recursos que quedaron cobrando | Ninguno: 0 clústeres, 0 máquinas y 0 discos (ver 7.1) |

El gasto se mantuvo bajo porque el clúster se creó justo antes de medir y se
borró en cuanto terminó la segunda corrida, con el disco del PVC incluido.
