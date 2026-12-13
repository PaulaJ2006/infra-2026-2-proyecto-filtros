# Arquitectura del servicio

El servicio tiene tres componentes, cada uno en su propio contenedor. El
despachador pide siempre al mismo nombre, `http://trabajador:8000`, y la capa
de red escoge la réplica.

## 1. Componentes

| Componente | Tecnología | Qué hace | ¿Se replica? |
|---|---|---|---|
| Trabajador | Python + motor C++ | Recibe una imagen y la cadena de filtros, corre el motor y devuelve el resultado. El cómputo de los filtros es en C++; Python solo recibe y responde. | Sí |
| Despachador | Python | Lee el lote, lo reparte con varias peticiones en vuelo, recoge las salidas, las escribe y reporta el throughput. | No, una sola réplica |
| Almacenamiento | Volumen con `entrada/` y `salida/` | Guarda las imágenes de entrada del lote (`entrada/`) y las imágenes procesadas (`salida/`). Solo lo monta el despachador. | No |

## 2. Diagrama

```mermaid
flowchart LR
    subgraph red["Red de Compose o clúster de Kubernetes"]
        D["Despachador<br/>(Python)"]
        S{{"Servicio trabajador:8000"}}
        T1["Trabajador 1<br/>(Python + motor C++)"]
        T2["Trabajador 2<br/>(Python + motor C++)"]
        T3["Trabajador 3<br/>(Python + motor C++)"]
    end
    V[("Almacenamiento<br/>entrada/ y salida/")]
    D <-->|"lee el lote y escribe las salidas"| V
    D -- "POST /procesar" --> S
    S --> T1
    S --> T2
    S --> T3
```

## 3. Contrato HTTP del trabajador

| Ruta | Método | Respuesta correcta | Errores |
|---|---|---|---|
| `/procesar?filtros=...` | POST | `200` con la imagen en el cuerpo (`application/octet-stream`) y las cabeceras `X-Tiempo-Ms` (milisegundos, con decimales) y `X-Hilos` | `400`: falta el parámetro `filtros`, el cuerpo está vacío o incompleto, o el motor rechaza la petición (filtro desconocido, cadena imposible de aplicar o imagen ilegible). `404`: ruta distinta de `/procesar`. `411`: falta `Content-Length`. `413`: el cuerpo pasa del máximo (64 MiB por defecto). `500`: no se pudo ejecutar el motor o este falló. `504`: el motor tardó más de 120 s. |
| `/healthz` | GET | `200` con el texto `ok` | No tiene: si el proceso responde, está vivo. |
| `/readyz` | GET | `200` con el texto `listo` si el binario del motor existe y es ejecutable | `503` si el binario no está disponible. |

Un `GET` a `/procesar` responde `405` con la cabecera `Allow: POST`.

`/healthz` es la sonda de **liveness**: pregunta si el proceso está vivo, y si
falla, Kubernetes reinicia el contenedor. `/readyz` es la sonda de
**readiness**: pregunta si puede recibir trabajo ahora, y si falla, el Service
deja de enviarle peticiones, pero no lo reinicia.

El `400` es culpa de la petición y el `500` es falla del servidor. El motor
sale con código `1` cuando rechaza lo que recibió, y el trabajador lo traduce
a `400`. Cualquier otro código de salida del motor se responde como `500`.

## 4. Cómo reparte el despachador

El despachador no sabe cuántos trabajadores hay ni dónde están: pide siempre a `http://trabajador:8000`. Quien reparte es la capa de red. En Docker Compose, la resolución de nombres del servicio apunta a las réplicas; en Kubernetes lo hace el Service de tipo ClusterIP, que tiene una dirección fija y envía cada conexión nueva a una réplica lista.

El Service reparte **por conexión**, no por petición. Por eso el despachador abre una conexión nueva por cada imagen y mantiene hasta `CONCURRENCIA` peticiones en vuelo con un `ThreadPoolExecutor`: así las conexiones caen en réplicas distintas. Si reutilizara una sola conexión, casi todo el lote llegaría a una réplica. El reparto no es perfectamente parejo: en una prueba con Compose, con 3 réplicas y 12 imágenes, quedó en 3, 4 y 5.

Subir de 1 a 4 trabajadores no cambia una línea del despachador, porque solo cambia cuántas réplicas hay detrás del mismo nombre. Esa propiedad es la que se mide.

## 5. Por qué las imágenes viajan en crudo

Base64 convierte cada 3 bytes en 4 caracteres, es decir, multiplica el tamaño por:

$$
\frac{4}{3}
$$

Una imagen de 1024×1024 con 3 canales ocupa $1024 \cdot 1024 \cdot 3 = 3\,145\,728$ bytes de píxeles más 17 de cabecera, es decir, $3\,145\,745$ bytes. En base64 ocuparía $4 \cdot \lceil 3\,145\,745 / 3 \rceil = 4\,194\,328$ bytes, o sea $1\,048\,583$ bytes más (cerca de 1 MiB) por cada petición. En el lote de 64 imágenes son unos 64 MiB más que viajar por la red, además de la conversión en los dos extremos: el despachador codifica y el trabajador decodifica, y lo mismo con la respuesta. Mandar los bytes tal cual evita ese aumento y esas conversiones.

## 6. Por qué solo el despachador monta el almacenamiento

Los trabajadores reciben y devuelven las imágenes por HTTP, así que no guardan estado: cualquiera puede atender cualquier petición. Si todos escribieran en el mismo disco, tendrían que coordinarse para no pisar los mismos archivos, y el disco se volvería un cuello de botella y un punto único de falla. En Kubernetes, además, un disco `ReadWriteOnce` solo puede montarse en un nodo, y uno compartido entre varios cuesta más. Con un único dueño del disco, los trabajadores se replican sin coordinarse.
