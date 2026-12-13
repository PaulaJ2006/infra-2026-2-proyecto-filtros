# Procesamiento de imágenes por lotes

Motor de filtros en C++ con OpenMP, un trabajador que lo expone por HTTP y un
despachador que reparte el lote entre varios trabajadores.

## Integrantes

| Nombre completo | Código | Correo institucional |
|---|---|---|
| Oliver De Jesus Arboleda Baez | 2459684 | oliver.arboleda@correounivalle.edu.co |
| Juan Camilo Gil Agudelo | 2459531 | juan.gil.agudelo@correounivalle.edu.co |
| Manuela Delgado Aguirre | 2459640 | manuela.delgado@correounivalle.edu.co |
| Paula Jimena Bohorquez Bermudez | 2459409 | paula.bohorquez@correounivalle.edu.co |

El informe está en [`docs/`](docs/).

## Qué trae el repositorio

```
motor/            el motor en C++ con OpenMP
  src/            lectura y escritura de PPM y PGM, y los filtros
  tests/          pruebas de corrección y el comparador byte a byte
  bench/          arnés de medición y generador de la imagen de medición
trabajador/       capa HTTP sobre el motor
despachador/      reparto del lote
mediciones/       las tablas que alimentan el informe
deploy/local/     el servicio completo con Docker Compose
deploy/nube/      los manifiestos del clúster
docs/             el informe, en cuatro archivos más el índice
```

De los filtros vienen resueltos la escala de grises y el desenfoque de caja de
3x3, cada uno en su versión secuencial y en su versión paralela, y la
ecualización del histograma (`ecualizar`, en `motor/src/histograma.cpp`), que
además deja disponible el histograma para Otsu. El desenfoque gaussiano
separable, Sobel y Otsu están declarados en `motor/src/filtros.hpp` y sin
implementar.

## Construir y correr el motor

```console
$ cd motor
$ make
g++ -std=c++17 -O2 -Wall -Wextra -fopenmp -Isrc -o motor src/main.cpp src/filtros.cpp src/histograma.cpp src/imagen.cpp
g++ -std=c++17 -O2 -Wall -Wextra -fopenmp -Isrc -o comparar tests/comparar.cpp
g++ -std=c++17 -O2 -Wall -Wextra -fopenmp -Isrc -o generar bench/generar.cpp src/imagen.cpp
g++ -std=c++17 -O2 -Wall -Wextra -fopenmp -Isrc -o arnes bench/arnes.cpp src/filtros.cpp src/histograma.cpp src/imagen.cpp
g++ -std=c++17 -O2 -Wall -Wextra -fopenmp -Isrc -o histogramas tests/histogramas.cpp src/filtros.cpp src/histograma.cpp src/imagen.cpp
```

El motor recibe la cadena de filtros separados por comas, la imagen de entrada
y la de salida. Con `--secuencial` corre la versión de un hilo:

```console
$ ./motor gris tests/datos/entrada.ppm /tmp/salida.pgm
$ ./motor caja,caja tests/datos/entrada.ppm /tmp/suave.ppm --secuencial
```

La cadena del lote es `gris,gaussiano,sobel,otsu`: entra un PPM de color y
sale un PGM binario. Cada filtro necesita cierto número de canales y entrega
otro, así que el motor recorre la cadena llevando la cuenta y la rechaza antes
de aplicar nada cuando un filtro no va a recibir lo que necesita. `gris` pide
tres canales y devuelve uno; `sobel` y `otsu` piden uno; `caja` y `gaussiano`
trabajan con cualquiera de los dos.

## Las pruebas

```console
$ make pruebas
Salida esperada, calculada aparte:
  ok    gris sobre la imagen de prueba
  ok    caja sobre la imagen de prueba
  ok    ecualizar sobre la imagen de prueba
  ok    gaussiano sobre la imagen de prueba
  ok    sobel sobre la imagen de prueba
Lectura y escritura:
  ok    gris rechaza una imagen de un canal
  ok    caja sobre un canal escribe P5
Paralelo contra secuencial, imagen de 512x512:
  ok    gris idéntico con uno y con varios hilos
  ok    caja idéntico con uno y con varios hilos
  ok    sobel idéntico con 1 hilo(s) y secuencial
  ok    sobel idéntico con 8 hilo(s) y secuencial
  ok    gaussiano idéntico con 1 hilo(s) y secuencial
  ok    gaussiano idéntico con 8 hilo(s) y secuencial
  ok    ecualizar idéntico con 1 hilo(s) y secuencial
  ok    ecualizar idéntico con 8 hilo(s) y secuencial
  ok    otsu idéntico con 1 hilo(s) y secuencial
  ok    otsu idéntico con 8 hilo(s) y secuencial
  ok    cadena completa con 1 hilo(s) y secuencial
  ok    cadena completa con 8 hilo(s) y secuencial
Histograma, todas las variantes:
  ok    las cuatro formas de contar coinciden con 1, 2 y 8 hilos
Gaussiano, separable contra directa:
  ok    separable, directa y paralelo coinciden con 1, 2 y 8 hilos
Filtro desconocido:
  ok    la cadena con un filtro inexistente se rechaza
Cadenas que no se pueden aplicar:
  ok    sobel se rechaza antes de aplicar nada
  ok    gris,gris se rechaza antes de aplicar nada
  ok    otsu se rechaza antes de aplicar nada
  ok    ecualizar se rechaza antes de aplicar nada

todas las pruebas pasaron
```

Las salidas esperadas de `tests/datos/` se calcularon con una implementación
aparte de las mismas definiciones, así que una prueba que pasa dice que las
dos coinciden. Un filtro nuevo se prueba igual: su salida paralela tiene que
ser idéntica byte a byte a la secuencial, y `comparar` es quien lo dice.

## Medir

La imagen de medición es de 4096x4096 y no se versiona: la escribe el
generador, que produce siempre el mismo archivo.

```console
$ ./generar /tmp/medicion.ppm 4096 4096
escrito /tmp/medicion.ppm: 4096x4096, 50331648 bytes de píxeles
```

El arnés cronometra solo la llamada al filtro, con la imagen ya en memoria, y
escribe una fila por repetición. El número de hilos sale de
`OMP_NUM_THREADS`; el resumen de la mediana descarta la primera corrida.

```console
$ OMP_NUM_THREADS=1 ./arnes gris /tmp/medicion.ppm 3 --encabezado
filtro,hilos,repeticion,milisegundos
gris,1,1,2.51226
gris,1,2,2.46808
gris,1,3,2.09325
gris con 1 hilo: mediana 2.28067 ms sobre 2 corridas
```

`bench/medir.sh` recorre 1, 2, 4 y 8 hilos para los filtros que se le pasen y
deja la tabla completa en `mediciones/motor.csv`:

```console
$ bash bench/medir.sh /tmp/medicion.ppm gris caja
escrito ../mediciones/motor.csv con 40 filas
```

`bench/medir_histograma.sh` mide las tres formas de contar el histograma
dentro de la ecualización y la versión secuencial, y deja
`mediciones/histograma.csv`. El análisis está en
[`docs/02-motor.md`](docs/02-motor.md#medición):

```console
$ bash bench/medir_histograma.sh /tmp/medicion.ppm
```

## El trabajador

`trabajador/app.py` expone el motor por HTTP. Solo usa la biblioteca estándar
de Python. Desde la raíz del repositorio, con el motor ya compilado:

```console
$ MOTOR=motor/motor PUERTO=8000 OMP_NUM_THREADS=2 python3 trabajador/app.py
$ curl -s --data-binary @motor/tests/datos/entrada.ppm \
      "localhost:8000/procesar?filtros=gris" -o salida.pgm -D -
```

| Ruta | Respuesta |
|---|---|
| `POST /procesar?filtros=gris,sobel` | La imagen procesada, con las cabeceras `X-Tiempo-Ms` y `X-Hilos`. Filtro desconocido, cadena imposible o imagen ilegible dan 400 con el motivo; un cuerpo mayor de 64 MB, 413 |
| `GET /healthz` | 200 si el proceso está vivo |
| `GET /readyz` | 200 si el motor existe, arranca y contesta; 503 con el motivo si no. Ejecuta el motor sin argumentos (unos 2 ms, con tiempo de espera de 2 s), así que un binario corrupto o sin `libgomp` no recibe tráfico |

Sus pruebas arrancan el servidor contra el motor de verdad:

```console
$ python3 -m unittest trabajador/test_app.py -v
```

## Pruebas automáticas

`.github/workflows/probar.yml` corre en cada push: compila el motor con
`-Wall -Wextra -Werror`, corre `make test` y las pruebas del trabajador,
construye las dos imágenes y arranca el contenedor del trabajador de verdad
(`trabajador/prueba_contenedor.sh`). Los detalles están en
[`docs/03-despliegue.md`](docs/03-despliegue.md).

## Convenciones que no cambian

De ellas depende que la comparación byte a byte signifique algo.

1. **Bordes por repetición del píxel más cercano.** La vecindad que se sale de
   la imagen usa el píxel del borde: las coordenadas se recortan a
   `[0, ancho-1]` y `[0, alto-1]`. No se rellena con ceros ni se recorta la
   salida.
2. **Acumulación en `double` y redondeo al final**, al entero más cercano con
   los empates hacia arriba, saturando a `[0, 255]`. Están en `redondear()`.
3. **Las reducciones son sobre enteros.** El histograma acumula contadores
   enteros y Otsu trabaja sobre el histograma, así que el resultado no depende
   del orden en que los hilos acumulen.
