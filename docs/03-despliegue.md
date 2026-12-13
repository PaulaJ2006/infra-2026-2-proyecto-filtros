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

<!-- PENDIENTE (Persona 1): throughput local con 1 y 4 trabajadores. -->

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

**Lo que hubo que resolver.** La creación falló tres veces antes de funcionar, y
cada causa venía de la organización y no del código:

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

<!-- PENDIENTE (Persona 1): Deployment, Service y ConfigMap, con la justificación de requests y limits. -->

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

**Evidencia.** Corrida de `desplegar`:(https://github.com/PaulaJ2006/infra-2026-2-proyecto-filtros/actions/runs/49148259730)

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

<!-- PENDIENTE (Persona 1): configuración, evidencia y los dos hallazgos corregidos. -->

## 6. Throughput de los cuatro escenarios

El throughput es el número de imágenes procesadas sobre el tiempo de pared
que tardó el lote completo:

$$
X = \frac{\text{imágenes}}{\text{segundos}}
$$

| Entorno | Trabajadores | Hilos por trabajador | Concurrencia | Imágenes | Segundos | Imágenes/s |
|---|---|---|---|---|---|---|
| Local | 1 | 2 | 8 | 64 | | |
| Local | 4 | 2 | 8 | 64 | | |
| GKE | 1 | | | 64 | | |
| GKE | 3 | | | 64 | | |

<!-- PENDIENTE (Persona 3): medición en GKE con 1 y 3 réplicas. -->

## 7. Gasto del crédito y apagado del clúster

El clúster se borra con [`deploy/nube/apagar.sh`](../deploy/nube/apagar.sh)
en cuanto termina la medición. El orden importa: el disco del
PersistentVolumeClaim es un disco persistente de Compute Engine, y borrar el
clúster no siempre lo borra. Un disco huérfano sigue cobrando después de que
el clúster desaparece. Por eso el script primero borra los recursos de
Kubernetes para que se libere el disco, después borra el clúster y al final
lista clústeres, máquinas y discos del proyecto, que deben salir vacíos. Esa
salida queda en `mediciones/nube/apagado.txt` y es la evidencia del apagado.

<!-- PENDIENTE (Persona 3): cifra del tablero de facturación, orden de borrado y evidencia. -->
