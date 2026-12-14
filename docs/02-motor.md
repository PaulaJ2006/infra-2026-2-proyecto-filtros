# El motor

## Histograma y ecualización

### Qué calcula

Ecualizar el histograma reparte los niveles de gris para que la imagen use
todo el rango de 0 a 255. Con `N` píxeles, `h(v)` los píxeles de nivel `v` y
`c(v) = h(0) + ... + h(v)` el histograma acumulado, el nivel de salida es

$$
O(v) = \operatorname{redondeo}\!\left(\frac{c(v) - c_{min}}{N - c_{min}} \cdot 255\right)
$$

donde `c_min` es el acumulado del primer nivel que tiene píxeles. Dos casos
límite se resuelven de forma explícita:

- **Una imagen con un solo nivel** tiene `N = c_min`, y la fracción dividiría
  por cero. No hay contraste que levantar, así que se devuelve igual.
- **Una imagen de color** no tiene un único histograma. La ecualización pide
  un canal, y `cadena_invalida` de [`main.cpp`](../motor/src/main.cpp) la
  rechaza antes de aplicar ningún filtro, igual que a `sobel` y `otsu`. En la
  cadena del lote va después de `gris`.

### Cómo está organizado

Todo vive en [`histograma.cpp`](../motor/src/histograma.cpp), aparte de
`filtros.cpp`, y se declara en `filtros.hpp`. Ecualizar son tres fases, y solo
la primera es difícil de paralelizar:

| Fase | Trabajo | Cómo se paraleliza |
|---|---|---|
| Contar | `N` incrementos sobre 256 contadores | Es una **reducción**: el cuidado está aquí, y es lo que se mide |
| Tabla | 256 sumas acumuladas | No se paraleliza: son 256 operaciones, nada frente a 16,7 millones de píxeles |
| Aplicar | Un acceso a la tabla por píxel | Es un **map**: cada salida depende solo de su entrada. `parallel for` por filas, que es el orden en memoria |

Las cuatro variantes de ecualización comparten la tabla y el map y cambian solo
la función que cuenta (`ecualizar_con` recibe esa función). Así, lo que se
mide entre una y otra es el conteo, no otra cosa.
`histograma_secuencial` y `histograma_paralelo` quedan disponibles para Otsu,
que también parte del histograma.

### Tres formas de contar en paralelo

Las tres reparten las filas con `schedule(static)`. Lo que cambia es dónde
escribe cada hilo.

| Variante | Qué hace | Qué se espera |
|---|---|---|
| `atomico` | Un solo histograma compartido, con `#pragma omp atomic` en cada incremento | Correcta, pero los hilos se ponen en fila sobre los mismos 256 contadores |
| `sin_relleno` | Un histograma por hilo, todos seguidos en un único arreglo, que se suman al final | Sin disputa por los contadores |
| `paralelo` (la que usa el motor) | Igual, pero cada histograma es una `struct alignas(64)` | Lo mismo, y sin que un histograma comparta línea de caché con el vecino |

**False sharing.** Dos hilos que escriben en datos distintos pero de la misma
línea de caché (64 B) se invalidan la línea el uno al otro aunque no compartan
ningún dato. Cada histograma privado ocupa `256 x 8 B = 2048 B`, que ya es
múltiplo de 64, así que el tamaño no obliga a rellenar. Lo que no se garantiza
es el **comienzo**: el reservador de memoria solo asegura 16 B de alineación,
y un histograma que empieza a mitad de línea comparte esa línea con el último
del hilo anterior. `alignas(64)` fija el comienzo en una línea propia. En la variante sin relleno,
la línea compartida solo contiene los primeros contadores de un histograma y
los últimos del anterior, así que la disputa se limita a los niveles de los
extremos y solo ocurre si dos hilos los tocan a la vez.

### Por qué la salida paralela es idéntica a la secuencial

Las reducciones son sobre enteros, y la suma de enteros no depende del orden:
da igual qué hilo cuente qué fila y en qué orden se sumen los privados. Con
reales habría que fijar el orden, porque `(a + b) + c` y `a + (b + c)` pueden
dar distinto. Por eso `comparar` puede exigir igualdad byte a byte y no
«parecido».

Cómo se comprueba, en `make pruebas`:

- La salida de `ecualizar` sobre una imagen de 8x4 con niveles repetidos de
  forma desigual se compara con
  [`ecualizada.pgm`](../motor/tests/datos/ecualizada.pgm), que escribió
  [`referencia_ecualizar.py`](../motor/tests/referencia_ecualizar.py). Esa
  referencia redondea con enteros exactos, `(2·num·255 + den) // (2·den)`, y no
  comparte código con el motor, que lo hace en `double`. Que coincidan byte a
  byte dice que las dos formas de leer la definición dan lo mismo, también en
  los empates que caen justo en `.5`. Por eso la tabla multiplica antes de
  dividir.
- [`histogramas.cpp`](../motor/tests/histogramas.cpp) compara las cuatro
  formas de contar contra la secuencial y las cuatro ecualizaciones contra la
  secuencial, con 1, 2 y 8 hilos (`omp_set_num_threads`), sobre una imagen de
  512x512 de poco contraste. Comprueba además que el contraste se estira a
  0 y 255, que una imagen plana vuelve igual y que una de tres canales se
  rechaza.
- `pruebas.sh` repite la comparación paralelo contra secuencial a través del
  ejecutable, con `OMP_NUM_THREADS=1` y `=8`.

### Medición

**Máquina.** Portátil con AMD Ryzen 5 5600H: 6 núcleos físicos y 12 hilos
lógicos (SMT), L1d de 32 KiB y L2 de 512 KiB por núcleo, L3 de 16 MiB. Fedora
44, `g++ 16.2.1` con `-O2 -fopenmp`. Había un navegador abierto, con carga de
fondo (carga media entre 1,2 y 1,5). Las cifras absolutas cambian con la máquina; lo que
importa es la forma de las curvas.

**Método.** Imagen gris de 4096x4096 (la de medición pasada por `gris`), 21
corridas por punto, mediana de las 20 últimas. El cronómetro rodea solo la
llamada a la ecualización, con la imagen ya en memoria. El tiempo secuencial
de referencia es de 42,8 ms. Los datos crudos están en
[`mediciones/histograma.csv`](../mediciones/histograma.csv).

Se usaron 21 corridas porque las **dos primeras salen más lentas** (a 4 hilos,
unos 20 ms contra 12 ms en régimen) y el arnés solo descarta la primera. Con
9 corridas la mediana de un punto se fue a 21 ms, y una variante parecía casi el doble de
lenta que la otra (21 contra 12 ms a 4 hilos); al repetir con más corridas
desapareció. Se anota porque es el tipo de resultado que engaña si se mide
poco.

**Speedup y eficiencia** son `S = T_sec / T_p` y `E = S / p`.

| Variante | Hilos | Mediana (ms) | Speedup | Eficiencia |
|---|---|---|---|---|
| `atomico` | 1 | 81,6 | 0,52 | 0,52 |
| `atomico` | 2 | 52,7 | 0,81 | 0,41 |
| `atomico` | 4 | 53,3 | 0,80 | 0,20 |
| `atomico` | 8 | 53,8 | 0,80 | 0,10 |
| `sin_relleno` | 1 | 44,6 | 0,96 | 0,96 |
| `sin_relleno` | 2 | 23,3 | 1,83 | 0,92 |
| `sin_relleno` | 4 | 12,4 | 3,46 | 0,87 |
| `sin_relleno` | 8 | 10,4 | 4,11 | 0,51 |
| `paralelo` | 1 | 42,6 | 1,00 | 1,00 |
| `paralelo` | 2 | 22,2 | 1,93 | 0,97 |
| `paralelo` | 4 | 12,1 | 3,54 | 0,89 |
| `paralelo` | 8 | 10,1 | 4,25 | 0,53 |

**Lo que dicen los números**

1. **Compartir el histograma pierde contra no paralelizar.** `atomico` es más
   lento que la versión secuencial con cualquier número de hilos (speedup de
   0,52 a 0,81). Con un hilo ya tarda casi el doble (81,6 contra 42,8 ms): la
   instrucción atómica cuesta aunque nadie compita. Y desde 2 hilos el tiempo queda clavado en unos
   53 ms aunque se cuadruplique el número de hilos: lo que lo limita es el
   acceso serializado a los mismos contadores, no el cómputo. Es consistente
   con la disputa de las líneas de caché; no se midió con `perf`, así que es
   la explicación probable y no una prueba.
2. **Los histogramas privados escalan.** La versión privada llega a 4,25x con
   8 hilos y mantiene eficiencia de 0,97 con 2 y de 0,89 con 4.
3. **El relleno apenas se nota, y lo que se nota no es false sharing.**
   `paralelo` es entre un 2 y un 5 % más rápida que `sin_relleno`. Pero esa
   diferencia ya está con **un solo hilo** (42,6 contra 44,6 ms), donde el
   false sharing no puede existir. Ese resto viene de otra cosa, que no se
   investigó, y el relleno no se puede acreditar con una mejora que se mide
   igual sin él. Se mantiene porque es barato y cubre el caso en que el
   reservador entregue un bloque mal alineado, no porque se haya medido una
   ganancia.

**Dónde se detiene el escalado.** Con 8 hilos la eficiencia cae a 0,53. Para
saber si es código secuencial o es la máquina se midió también con 5, 6, 7 y
12 hilos (variante `paralelo`,
[`histograma-nucleos.csv`](../mediciones/histograma-nucleos.csv)) y se calculó
la fracción secuencial efectiva de Karp-Flatt,
`e = (1/S - 1/p) / (1 - 1/p)`: si el límite fuera código secuencial (ley de
Amdahl), `e` sería constante.

| Hilos | Mediana (ms) | Speedup | Eficiencia | `e` |
|---|---|---|---|---|
| 2 | 22,3 | 1,92 | 0,96 | 0,041 |
| 4 | 11,9 | 3,58 | 0,90 | 0,039 |
| 5 | 9,9 | 4,33 | 0,87 | 0,038 |
| 6 | 8,7 | 4,94 | 0,82 | 0,043 |
| 7 | 11,6 | 3,69 | 0,53 | 0,149 |
| 8 | 10,0 | 4,26 | 0,53 | 0,126 |
| 12 | 10,1 | 4,22 | 0,35 | 0,168 |

Hasta 6 hilos `e` se queda en torno a 0,04: un 4 % del tiempo (unos 1,7 ms)
es secuencial, y el escalado es el que predice Amdahl. En cuanto se pasa de
los 6 núcleos físicos, `e` se triplica y **7 hilos tardan más que 6**. Los
hilos adicionales no encuentran núcleos libres, comparten uno con otro hilo
por SMT, y con `schedule(static)` el reparto es parejo en filas pero no en
velocidad: el hilo que comparte núcleo marca el tiempo de todos. Es la
explicación coherente con el salto, pero no se probó con `schedule(dynamic)`.
La consecuencia práctica: **el punto de 8 hilos que pide el enunciado ya está
más allá de los núcleos físicos de esta máquina**, y su speedup (4,25) es menor
que el de 6 hilos (4,94). Conviene decirlo al leer cualquier curva de speedup
del motor.

**Límites de la medición.** Una sola máquina, un portátil con carga de fondo y
una sola imagen de 4096x4096. La imagen de medición mezcla rampas, tablero y
grano, así que el reparto de niveles es amplio y no se midió cómo cambia con
histogramas muy concentrados, que son los que más disputa darían a la versión
atómica.

### Reproducir

```console
$ cd motor
$ make
$ ./generar /tmp/medicion.ppm 4096 4096
$ bash bench/medir_histograma.sh /tmp/medicion.ppm
$ HILOS="1 2 4 5 6 7 8 12" SALIDA=../mediciones/histograma-nucleos.csv \
      bash bench/medir_histograma.sh /tmp/medicion.ppm
```

## Sobel

### Tiempo, speedup y eficiencia

Imagen de medición de 4096×4096 generada con `generar` y pasada a gris con
el motor, porque Sobel solo acepta un canal. Cada fila es la mediana de 10
corridas: el arnés hace 11 y descarta la primera. Entre corchetes van el
mínimo y el máximo de esas 10. El speedup se calcula contra la versión
secuencial, no contra la paralela con un hilo:

$$
S_p = \frac{T_s}{T_p} \qquad E_p = \frac{S_p}{p}
$$

| Versión | Hilos | Tiempo (ms) | Speedup | Eficiencia |
|---|---|---|---|---|
| Secuencial | 1 | 197,1 [178,4–219,5] | — | — |
| Paralela | 1 | 196,6 [186,9–227,0] | 1,00 | 1,00 |
| Paralela | 2 | 97,5 [94,2–101,3] | 2,02 | 1,01 |
| Paralela | 4 | 55,3 [49,7–58,4] | 3,56 | 0,89 |
| Paralela | 8 | 46,5 [45,1–50,1] | 4,23 | 0,53 |

Máquina: Intel Core i5-1038NG7 a 2,0 GHz, 4 núcleos físicos con
hyperthreading (8 hilos lógicos), macOS, `g++-16 -O2 -fopenmp`, conectada a
la corriente. Datos crudos en `mediciones/sobel-secuencial.csv` y
`mediciones/sobel.csv`, producidos con `bash bench/medir_sobel.sh`. Se
midió dos veces seguidas y las medianas de las dos pasadas difieren en menos
de un 5 %. Las mediciones previas se descartaron: con el equipo en batería
y macOS ocupando unos dos núcleos y medio en tareas de fondo después del
arranque, la versión de un hilo daba entre 212 y 346 ms de una pasada a
otra. Esta se tomó cuando la carga del sistema bajó de 1,5.

### Lectura

- **Con un hilo, la versión paralela tarda lo mismo que la secuencial.**
  El costo de abrir la región paralela y repartir las filas no se nota
  frente a los 16,7 millones de píxeles de la imagen.
- **Hasta 2 hilos el speedup es lineal.** Cada píxel de salida depende solo
  de la entrada, así que no hay sincronización dentro del bucle, y el
  reparto estático por bandas de filas da a cada hilo el mismo trabajo.
- **Con 4 hilos la eficiencia baja a 0,89.** Los 4 núcleos físicos están
  ocupados. Con más núcleos activos el procesador baja la frecuencia del
  turbo, y los cuatro comparten la caché L3 y el ancho de banda a memoria:
  cada píxel lee 8 vecinos y escribe uno, con poco cálculo por byte movido.
- **De 4 a 8 hilos se gana poco (de 55 a 46 ms).** Los hilos 5 a 8 no son
  núcleos nuevos sino hyperthreading: comparten las unidades de cálculo del
  núcleo con otro hilo y solo aprovechan los ciclos en que este espera a la
  memoria. Por eso la eficiencia calculada contra 8 hilos (0,53) subestima
  el uso de la máquina: frente a los 4 núcleos físicos el speedup de 4,23 es
  algo más que lineal.

## Gaussiano separable

### Qué calcula

El desenfoque gaussiano pesa la vecindad con una campana en vez de promediarla
plana. Se usa el núcleo binomial de 5 posiciones

$$
k = \frac{1}{16}\,[\,1\ \ 4\ \ 6\ \ 4\ \ 1\,]
$$

La máscara de 5x5 es el producto exterior de `k` consigo mismo, $K(i,j) = k_i\,k_j$,
y por eso se puede calcular en dos pasadas de una dimensión. Primero en
horizontal, guardando el resultado intermedio `T` en `double`, y después en
vertical:

$$
T(x,y) = \sum_{i=-2}^{2} k_i\, I(x+i,\,y)
\qquad
O(x,y) = \operatorname{redondeo}\!\left(\sum_{j=-2}^{2} k_j\, T(x,\,y+j)\right)
$$

La forma directa hace $\sum_j\sum_i k_j\,k_i\,I(x+i,\,y+j)$ en una sola pasada.
Las dos son la misma suma con los términos agrupados distinto: sacando
$k_j$ como factor común de la suma interna queda exactamente $T$. El patrón es
un **stencil** (cada salida lee una vecindad), ahora en dos pasadas.

### Bordes y redondeo

Los bordes siguen la convención del enunciado: repetición del píxel más
cercano, es decir, `x` y `y` recortados a $[0, W-1]$ y $[0, H-1]$ con
`recortar`. En la forma directa se recortan las dos coordenadas por separado,
y en la separable cada pasada recorta la suya. Como recortar `x` no depende de
`y` ni al revés, las dos formas leen los mismos píxeles en los bordes.

El redondeo es solo al final (al entero más cercano, empates hacia arriba, y
saturado a $[0, 255]$). `T` se mantiene en `double` y no se redondea entre
pasadas.

### Por qué directo y separable dan la misma salida

Los pesos $k_i$ son múltiplos de $1/16$ y los productos $k_j\,k_i$ son
múltiplos de $1/256$: todos se representan **exactos** en `double`. Multiplicar
y sumar enteros de 0 a 255 con esos pesos no introduce ningún error de
redondeo, así que `T` es exacto y la suma final de las dos formas da el mismo
valor antes de redondear. Por eso `comparar` puede exigir igualdad byte a byte
entre separable y directa, y no «parecido».

### Cómo se prueba

- **Contra una referencia en Python.**
  [`referencia_gaussiano.py`](../motor/tests/referencia_gaussiano.py) calcula
  la salida esperada con enteros exactos: pesos $[1,4,6,4,1]$, que suman 16(256 en 2D) y el redondeo $\lfloor (2\cdot num + 256) / 512 \rfloor$,
  sin compartir código con el motor. Su salida es
  [`gaussiano.pgm`](../motor/tests/datos/gaussiano.pgm), y `pruebas.sh` la
  compara byte a byte con la del ejecutable sobre la imagen de prueba.
- **Separable contra directa, y paralelo contra secuencial.**
  [`tests/gaussiano.cpp`](../motor/tests/gaussiano.cpp) (`make pruebas` lo
  corre como `./gaussianos`) usa imágenes pseudoaleatorias de tamaños chicos y
  raros a propósito (1x1, 2x3, 5x5, 37x29 y 64x64), con 1 y con 3 canales, para
  que los bordes pesen mucho. Comprueba que la separable es idéntica a
  `gaussiano_directo` y que la paralela es idéntica a la secuencial con 1, 2 y
  8 hilos (`omp_set_num_threads`). Comprueba además que una imagen de un solo
  valor queda igual.
- **A través del ejecutable.** `pruebas.sh` corre `./motor gaussiano` sobre
  una imagen más grande, en secuencial y con 1 y 8 hilos
  (`OMP_NUM_THREADS`), y compara cada salida con la secuencial usando
  `comparar`.

### Paralelización: reparto por filas

Se reparten las **filas**, no las columnas. La imagen se guarda por filas, así
que un bloque de filas consecutivas es un bloque contiguo en memoria: cada
hilo lee y escribe líneas de caché de 64 B completas y nunca toca las filas de
otro. Repartir por columnas obligaría a saltar de fila en fila en cada paso.

La planificación es estática: cada fila cuesta lo mismo (no hay trabajo que
dependa de los datos), así que repartir bloques iguales desde el principio
equilibra la carga sin pagar el costo de pedir trabajo en tiempo de ejecución
que tendría `schedule(dynamic)`.

Una precisión sobre el código. Después de la optimización de localidad
(sección siguiente), `gaussiano_fusionado` no usa `parallel for`: abre una
región `#pragma omp parallel` y cada hilo calcula su bloque de filas,
`[alto·id/hilos, alto·(id+1)/hilos)`. Es el mismo tipo de reparto que
`schedule(static)` (bloques contiguos casi iguales), pero escrito a mano
porque cada hilo necesita conocer dónde empieza su bloque para llenar el
anillo de cinco filas de `T` que mantiene en privado. El costo es que cada hilo
recalcula las 4 filas de `T` del borde de su bloque, un $4/\text{filas del bloque}$
de trabajo extra, menos del 1 % con 4096 filas y 8 hilos.

### Directa contra separable, con un hilo

El enunciado pide comparar las dos formas con un solo hilo antes de hablar de
hilos: la forma directa cuesta 25 productos por píxel y componente, la
separable 10 (5 por pasada). Se midieron con el mismo arnés (`arnes`), sobre la
imagen de 4096x4096 pasada a gris, con 11 corridas por punto y la mediana de
las 10 últimas, con `OMP_NUM_THREADS=1` y `--secuencial`. Se hicieron tres
rondas alternando las dos formas, para que la carga de fondo les tocara por
igual. Datos crudos en
[`mediciones/gaussiano-directo-separable.csv`](../mediciones/gaussiano-directo-separable.csv).

| Forma | Ronda 1 (ms) | Ronda 2 (ms) | Ronda 3 (ms) | Mediana de las rondas (ms) |
|---|---|---|---|---|
| Directa 5x5 | 445,5 | 443,0 | 446,0 | **445,5** |
| Separable | 138,0 | 135,5 | 139,0 | **138,0** |

La separable es unas **3,2 veces más rápida** con un solo hilo
(445,5 / 138,0). Las tres rondas de cada forma quedan a menos de un 3 % entre
sí.

La relación de productos (25 contra 10) predice 2,5 veces, y se midió más. Lo
más probable es que haya dos causas más, que no se aislaron con un perfilador:
la forma directa hace en cada paso dos multiplicaciones y no una
(`K[j]·K[i]·pixel`) y recorta la columna en cada uno de los 25
accesos, y la separable que se mide es la versión **ya fusionada** (la que
usa el motor), que además evita escribir y leer una imagen intermedia
completa. Así que esta cifra mezcla la mejora algorítmica con la de localidad:
se mide qué gana el motor actual frente a la forma directa, no la separable
de dos pasadas por sí sola.

**Máquina de esta comparación.** Intel Core i5-1235U (10 núcleos físicos y 12
hilos lógicos), Windows, `g++ 16.2.0` (MSYS2) con
`-std=c++17 -O2 -Wall -Wextra -fopenmp`, conectada a la corriente y con el
navegador cerrado. Es otra máquina que la de las tablas de Sobel y de
localidad (i5-1038NG7, macOS): sirve para comparar las dos formas entre sí, no
para comparar tiempos absolutos con aquellas tablas.

La tabla de T(p), S(p) y E(p) del gaussiano para 1, 2, 4 y 8 hilos está en la
[medición común](#medición-común-los-filtros-nuevos-y-la-cadena-completa), y su
escalado antes y después de la optimización, en
[Optimización de localidad](#optimización-de-localidad-gaussiano-separable).

### Reproducir

```console
$ cd motor
$ make
$ ./generar /tmp/medicion.ppm 4096 4096
$ ./motor gris /tmp/medicion.ppm /tmp/medicion-gris.pgm
$ echo "filtro,hilos,repeticion,milisegundos" > ../mediciones/gaussiano-directo-separable.csv
$ for ronda in 1 2 3; do
      for f in gaussiano_directo gaussiano; do
          OMP_NUM_THREADS=1 ./arnes $f /tmp/medicion-gris.pgm 11 --secuencial >> ../mediciones/gaussiano-directo-separable.csv
      done
  done
```

## Otsu y la cadena del lote

### Qué calcula

Otsu escoge el umbral $t^*$ que maximiza la varianza entre clases:

$$
\sigma^2_B(t) = \omega_0(t)\,\omega_1(t)\,\bigl(\mu_0(t) - \mu_1(t)\bigr)^2
$$

con $\omega_0$ y $\omega_1$ la fracción de píxeles de cada clase y $\mu_0$,
$\mu_1$ sus medias. La salida es $0$ si $I(x,y) \le t^*$ y $255$ si no.
"Separar mejor" las dos clases significa que sus promedios queden lo más lejos
posible, pesando cada diferencia por el tamaño de los grupos: el factor
$\omega_0\,\omega_1$ evita que gane un umbral que deja un solo píxel en una
clase, porque ese grupo diminuto tendría un promedio muy lejano pero casi no
pesaría.

### Cómo está implementado

[`umbral_otsu`](../motor/src/filtros.cpp) recorre $t$ de 0 a 254 con dos
acumuladores, `peso0` y `suma0`, que crecen con el histograma, así que cada
umbral cuesta unas pocas operaciones y no una pasada por la imagen. La suma
total $\sum v\,h(v)$ se calcula una vez antes del ciclo, y
$\mu_1 = (\text{suma total} - \text{suma0}) / \text{peso1}$.
Todo son contadores enteros convertidos a `double`: cada $\mu$ sale de dividir
dos números enteros exactos, así que $t^*$ no depende del orden en que los
hilos cuenten.

### Decisiones que el enunciado no resuelve

| Caso | Decisión | Por qué |
|---|---|---|
| Empate de varianzas | Gana el **primer** $t$ que alcanza el máximo (se compara con `>` estricto) | Los empates ocurren en mesetas donde todos los umbrales separan igual de bien, así que cualquiera es válido. El primero es determinista y simple, y la versión secuencial y la paralela ejecutan el mismo código sobre el mismo histograma, así que eligen el mismo. |
| Umbral con una clase vacía | Se salta | Con $\omega_0 = 0$ o $\omega_1 = 0$ la media de esa clase dividiría por cero, y de todos modos no separaría nada: todos los píxeles quedarían en un solo grupo. |
| Imagen con un solo nivel | $t^* = 0$ | Ningún umbral produce dos clases, así que no se calcula ninguna varianza y queda el valor inicial. No se trata como error: la salida es una imagen binaria válida (toda negra si el nivel es 0, toda blanca si es mayor), y la cadena sigue funcionando. |

Un ejemplo del empate: con los píxeles `[10, 10, 200, 200]`, cada $t$ de 10 a
199 da $\sigma^2_B = 0{,}5 \cdot 0{,}5 \cdot (10-200)^2 = 9025$, y el umbral
elegido es $t^* = 10$.

### Paralelización

`otsu_paralelo` cambia dos cosas respecto a la secuencial: cuenta con
`histograma_paralelo` (histogramas privados por hilo, sumados al final) y reparte las filas de la binarización con `schedule(static)`. Se reparten las **filas** y no las columnas porque la imagen se guarda por filas: cada hilo recibe un bloque de filas contiguas en memoria, lee bytes vecinos y aprovecha cada línea de caché de 64 bytes completa,  con los demás, salvo y escribe solo en sus propias filas, así que no se pisa con los demás. Repartir por columnas obligaría a saltar de fila en fila en cada paso. El barrido de umbrales se deja **secuencial** a propósito.

### Cuánto pesa lo secuencial (Ley de Amdahl)

El barrido hace 255 vueltas sobre 256 contadores, sin importar el tamaño de la imagen. Por eso se estima su peso comparando una imagen de 16×16 (donde casi todo es el barrido) con una de 4096×4096, ambas con un hilo (mediana de 4 corridas):

$$
f \approx \frac{T_{16\times16}}{T_{4096\times4096}} = \frac{0{,}0022355\ \text{ms}}{32{,}72685\ \text{ms}} \approx 6{,}83 \cdot 10^{-5}
$$

$$
S(p) \le \frac{1}{f + \frac{1 - f}{p}} \qquad S(4) \le 3{,}9992 \qquad S(8) \le 7{,}996 \qquad S(\infty) \le \frac{1}{f} \approx 14\,640
$$

Es una cota **conservadora**: la imagen chica también incluye el histograma y
la reserva de memoria, así que $f$ sale ligeramente sobrestimado. No vale la
pena paralelizar el barrido: aun dejándolo secuencial, el speedup máximo con 8
hilos es 7,996 de un ideal de 8, y repartir 255 vueltas costaría más en crear
y sincronizar hilos que lo que ahorraría.

Máquina de esta estimación: Intel Core i5-10300H a 2,5 GHz, 4 núcleos físicos y 8 hilos lógicos, Ubuntu 24.04 sobre WSL2, `g++ 13.3.0` con `-O2 -fopenmp`.

### La cadena completa

El servicio aplica siempre `gris → gaussiano → sobel → otsu`. La salida paralela es
idéntica byte a byte a la secuencial con 1 y con 8 hilos, tanto para Otsu solo
como para la cadena completa; lo comprueba `make pruebas` (cuatro pruebas nuevas en [`pruebas.sh`](../motor/tests/pruebas.sh)) y se repite en el flujo de Actions.


## Medición común: los filtros nuevos y la cadena completa

Esta es la tabla de $T(p)$, $S(p)$ y $E(p)$ que pide el enunciado: los
cuatro filtros nuevos y la cadena completa, medidos **en una sola máquina y
en una sola sesión**, con el método común del enunciado. Los datos crudos
están en [`mediciones/motor.csv`](../mediciones/motor.csv), con las columnas
`filtro,hilos,repeticion,milisegundos`.

**Máquina.** Intel Core i5-1038NG7 a 2,0 GHz, con 4 núcleos físicos y 8 hilos
lógicos (hyperthreading), L2 de 512 KiB por núcleo, L3 de 6 MiB y 16 GB de
memoria. macOS 26.7.3, `g++-16` (Homebrew GCC 16.2.0) con
`-std=c++17 -O2 -fopenmp`, conectada a la corriente. Es la misma máquina de
las tablas de Sobel y de la optimización de localidad. La carga del sistema
estuvo entre 2,8 y 3,6 durante la medición, contando el propio arnés.

**Método.** Imagen de 4096x4096 de `generar`. La cadena recibe la imagen a
color, como en el servicio; los cuatro filtros reciben esa misma imagen
pasada a gris, porque Sobel, ecualizar y Otsu solo aceptan un canal y el
gaussiano la recibe en gris dentro de la cadena. Para cada número de hilos,
fijado con `OMP_NUM_THREADS`, se hacen 5 corridas: se descarta la primera y
se reporta la mediana de las otras 4. El cronómetro rodea solo el filtro, con
la imagen ya en memoria. En el modo `cadena` del arnés se cronometran las
cuatro etapas seguidas (`gris → gaussiano → sobel → otsu`), incluidas las
imágenes intermedias.

En esta tabla, el speedup se calcula contra la versión paralela con un hilo,
$S(p) = T(1)/T(p)$, como lo define el enunciado. Las tablas de Sobel y de
localidad usan la secuencial; en esta máquina las dos difieren menos de un
1 % (196,6 contra 197,1 ms en Sobel).

$$
S(p) = \frac{T(1)}{T(p)} \qquad E(p) = \frac{S(p)}{p}
$$

| Filtro | Hilos | $T(p)$ (ms) | $S(p)$ | $E(p)$ |
|---|---|---|---|---|
| Gaussiano | 1 | 211,3 | 1,00 | 1,00 |
| Gaussiano | 2 | 112,1 | 1,89 | 0,94 |
| Gaussiano | 4 | 62,3 | 3,39 | 0,85 |
| Gaussiano | 8 | 55,1 | 3,83 | 0,48 |
| Sobel | 1 | 199,2 | 1,00 | 1,00 |
| Sobel | 2 | 102,0 | 1,95 | 0,98 |
| Sobel | 4 | 54,6 | 3,64 | 0,91 |
| Sobel | 8 | 54,4 | 3,66 | 0,46 |
| Ecualizar | 1 | 29,2 | 1,00 | 1,00 |
| Ecualizar | 2 | 16,1 | 1,81 | 0,91 |
| Ecualizar | 4 | 8,8 | 3,33 | 0,83 |
| Ecualizar | 8 | 8,5 | 3,46 | 0,43 |
| Otsu | 1 | 30,1 | 1,00 | 1,00 |
| Otsu | 2 | 16,1 | 1,88 | 0,94 |
| Otsu | 4 | 8,5 | 3,53 | 0,88 |
| Otsu | 8 | 8,7 | 3,47 | 0,43 |
| **Cadena completa** | 1 | **505,3** | 1,00 | 1,00 |
| **Cadena completa** | 2 | **268,4** | 1,88 | 0,94 |
| **Cadena completa** | 4 | **151,7** | 3,33 | 0,83 |
| **Cadena completa** | 8 | **152,5** | 3,31 | 0,41 |

```mermaid
---
config:
  themeVariables:
    xyChart:
      plotColorPalette: "#9e9e9e, #1f77b4, #ff7f0e, #2ca02c, #d62728"
---
xychart-beta
    title "Speedup contra número de hilos (4096x4096, i5-1038NG7)"
    x-axis "Hilos" [1, 2, 4, 8]
    y-axis "Speedup" 0 --> 8
    line [1, 2, 4, 8]
    line [1, 1.89, 3.39, 3.83]
    line [1, 1.95, 3.64, 3.66]
    line [1, 1.88, 3.53, 3.47]
    line [1, 1.88, 3.33, 3.31]
```

Colores: gris, la recta ideal $S(p) = p$; azul, gaussiano; naranja, Sobel;
verde, Otsu; rojo, la cadena completa. El eje de hilos está en escala de
categorías: 1, 2, 4 y 8 quedan a la misma distancia.

### Lectura

- **La cadena escala como sus dos etapas pesadas.** Con un hilo, el gaussiano
  y Sobel suman 410 ms de los 505 de la cadena (81 %), y Otsu, 30 ms (6 %). El
  resto, unos 65 ms, es `gris` y el manejo de las imágenes intermedias, que no
  se midieron por separado. Ese resto escala peor que los filtros: restando
  las tres etapas medidas, pasa de unos 65 ms con un hilo a unos 26 ms con
  4 (2,5 veces). Por eso la eficiencia de la cadena con 4 hilos (0,83) queda
  por debajo de la del gaussiano (0,85) y la de Sobel (0,91).
- **Hasta 4 hilos, el límite es casi constante.** La fracción secuencial
  efectiva de Karp-Flatt, $e = (1/S - 1/p)/(1 - 1/p)$, da para la cadena 0,064
  con 2 hilos y 0,067 con 4. Si el límite fuera código secuencial, seguiría
  así con 8.
- **Con 8 hilos no se gana nada: 151,7 ms contra 152,5.** $e$ salta a 0,20. Los
  hilos 5 a 8 no son núcleos nuevos sino hyperthreading sobre los mismos 4, y
  los cuatro filtros se aplanan igual entre 4 y 8 hilos. Es el mismo salto que
  mostró el histograma al pasar los núcleos físicos del Ryzen. Medida contra
  los 4 núcleos físicos, la cadena con 8 hilos aprovecha la máquina en un
  83 % ($3{,}31 / 4$).
- **El barrido secuencial de Otsu no se nota en la cadena.** Pesa
  $6{,}8 \cdot 10^{-5}$ de Otsu (sección de Amdahl, más arriba), y Otsu es el
  6 % de la cadena.

**Qué tan estable es.** La medición completa se repitió enseguida, en la
misma sesión. En la cadena, las medianas de las dos rondas difieren menos de
un 1 % con 1, 2 y 4 hilos, y un 4 % con 8. En los filtros sueltos difieren
menos de un 7 %, salvo Sobel y Otsu con 8 hilos (11 %): con 8 hilos sobre
4 núcleos, cualquier proceso de fondo le quita un núcleo a algún hilo. La
tabla es la primera ronda. Las cifras también coinciden con las tablas
anteriores de esta máquina: Sobel con un hilo da 199,2 ms (196,6 en su tabla)
y el gaussiano optimizado, 211,3 ms (219,9 en la de localidad).

**Otras máquinas en este informe.** Las tablas del histograma (Ryzen 5 5600H)
y la estimación de Amdahl para Otsu (i5-10300H) se midieron en otras
máquinas, cada una completa en la suya. Sirven para comparar variantes dentro
de su tabla, no tiempos absolutos con esta. Todas las cifras de la tabla
común y de `motor.csv` salen de la máquina de arriba.

### Reproducir

```console
$ cd motor
$ make
$ ./generar /tmp/medicion.ppm 4096 4096
$ ./motor gris /tmp/medicion.ppm /tmp/medicion-gris.pgm
$ echo "filtro,hilos,repeticion,milisegundos" > ../mediciones/motor.csv
$ for filtro in gaussiano sobel ecualizar otsu cadena; do
      imagen=/tmp/medicion-gris.pgm
      [ "$filtro" = cadena ] && imagen=/tmp/medicion.ppm
      for hilos in 1 2 4 8; do
          OMP_NUM_THREADS=$hilos ./arnes "$filtro" "$imagen" 5 >> ../mediciones/motor.csv
      done
  done
```

El arnés imprime la mediana de cada punto por la salida de errores, y las
filas crudas van a `motor.csv`. En macOS hace falta el `g++` de Homebrew
(`make CXX=g++-16`), porque el compilador del sistema no trae OpenMP.

## Optimización de localidad: gaussiano separable

### Por qué el gaussiano

El enunciado pide aplicar la optimización al filtro que peor escale. Se
midieron los cuatro filtros nuevos con el mismo arnés, en la misma máquina y
la misma sesión, antes de tocar nada (11 corridas, mediana de las 10
últimas; eficiencia contra la versión secuencial):

| Filtro | $T_s$ (ms) | $E_2$ | $E_4$ | $E_8$ |
|---|---|---|---|---|
| Gaussiano (gris) | 313,5 | 0,93 | **0,74** | **0,40** |
| Sobel (gris) | 200,5 | 0,99 | 0,92 | 0,49 |
| Ecualizar (gris) | 31,4 | 0,97 | 0,86 | 0,46 |
| Otsu (gris) | 31,3 | 0,98 | 0,84 | 0,45 |
| Gaussiano (color) | 1107,1 | 0,83 | **0,58** | **0,31** |

El gaussiano es el que peor escala en las tres columnas, y a color es todavía
peor. Datos crudos en
[`mediciones/escalado-antes-localidad.csv`](../mediciones/escalado-antes-localidad.csv).

### Qué cambió en el acceso a memoria

De las opciones que da el enunciado se eligió **fusionar las dos pasadas para
que el arreglo intermedio quepa en caché**.

**Antes.** La pasada horizontal escribía la imagen intermedia $T$ completa y
después la pasada vertical la leía. $T$ guarda un `double` por componente,
ocho veces el tamaño de la imagen: 134 MB con la imagen gris de 4096x4096 y
403 MB a color. No cabe en ninguna caché (L3 de 6 MiB en esta máquina), así
que cada fila de $T$ salía a memoria al escribirla y volvía a entrar al
leerla en la segunda pasada. Además, `std::vector<double> t(n)` llenaba $T$
de ceros en un solo hilo antes de la región paralela. Medido aparte, eso
cuesta unos 12 ms en gris y unos 210 ms a color, casi una quinta parte del
tiempo secuencial a color, y no se reparte entre hilos.

**Después.** Cada hilo guarda solo las cinco filas de $T$ que necesita la
fila de salida que está calculando, en un anillo: la fila $v$ vive en la
ranura $v \bmod 5$. Para producir la fila $y$ hacen falta las filas
$y-2, \dots, y+2$; al pasar a $y+1$ se calcula solo la fila $y+3$, que ocupa
la ranura de la $y-2$, que ya no se usa. Así cada valor de $T$ se escribe y
se vuelve a leer mientras sigue en caché:

| | Antes | Después |
|---|---|---|
| Memoria para $T$ (gris 4096x4096) | 134 MB compartidos | 160 KB por hilo |
| Memoria para $T$ (color 4096x4096) | 403 MB compartidos | 480 KB por hilo |
| Dónde vive $T$ | memoria principal | L2 del núcleo (512 KiB) |
| Puesta en cero de $T$ | 1 hilo, toda la imagen | no hace falta |

Cada hilo recibe un bloque de filas consecutivas, el mismo reparto que daba
`schedule(static)`, y calcula por su cuenta las cuatro filas de $T$ del borde
de su bloque, que antes calculaba el hilo vecino. Es un trabajo extra de
$4/(\text{filas del bloque})$: menos del 1 % con 4096 filas y 8 hilos. El
código está en [`motor/src/gaussiano.cpp`](../motor/src/gaussiano.cpp)
(`gaussiano_fusionado`).

**La salida no cambia.** Cada valor de $T$ y cada suma vertical se calculan
con las mismas operaciones y en el mismo orden que antes. Además de
`make test`, se comparó con `comparar` la salida del código anterior contra
la del nuevo sobre las imágenes de 4096x4096, en gris y a color, en versión
secuencial y con 1, 2, 3, 4 y 8 hilos: los 12 pares son idénticos byte a
byte.

### Medición antes y después

Mismo arnés y mismo método que la tabla de Sobel: 11 corridas por punto,
mediana de las 10 últimas, y entre corchetes el mínimo y el máximo. Las dos
versiones se corrieron alternadas en la misma sesión, para que la carga de
fondo les tocara a las dos por igual.

$$
S_p = \frac{T_s}{T_p} \qquad E_p = \frac{S_p}{p}
$$

**Imagen gris de 4096x4096** (la que recibe el gaussiano en la cadena del lote):

| Hilos | Antes (ms) | $S$ | $E$ | Después (ms) | $S$ | $E$ | Antes / después |
|---|---|---|---|---|---|---|---|
| Secuencial | 312,5 [307,8–324,9] | — | — | 219,8 [218,5–223,1] | — | — | 1,42 |
| 1 | 307,6 [304,0–312,7] | 1,02 | 1,02 | 219,9 [216,3–221,7] | 1,00 | 1,00 | 1,40 |
| 2 | 166,8 [164,9–175,7] | 1,87 | 0,94 | 112,2 [110,6–114,5] | 1,96 | 0,98 | 1,49 |
| 4 | 99,9 [96,2–103,4] | 3,13 | 0,78 | 60,7 [57,2–115,5] | 3,62 | 0,91 | 1,65 |
| 8 | 95,7 [93,2–100,6] | 3,27 | 0,41 | 56,8 [54,5–76,1] | 3,87 | 0,48 | 1,69 |

**Imagen a color de 4096x4096** (la imagen de medición tal como sale de `generar`):

| Hilos | Antes (ms) | $S$ | $E$ | Después (ms) | $S$ | $E$ | Antes / después |
|---|---|---|---|---|---|---|---|
| Secuencial | 1084,2 [1079,0–1099,6] | — | — | 640,2 [636,5–650,4] | — | — | 1,69 |
| 1 | 1067,9 [1065,1–1080,5] | 1,02 | 1,02 | 641,1 [634,9–644,3] | 1,00 | 1,00 | 1,67 |
| 2 | 666,0 [658,3–709,5] | 1,63 | 0,81 | 333,8 [324,2–394,9] | 1,92 | 0,96 | 2,00 |
| 4 | 469,4 [461,2–566,6] | 2,31 | 0,58 | 175,2 [166,7–184,3] | 3,65 | 0,91 | 2,68 |
| 8 | 456,4 [450,9–480,5] | 2,38 | 0,30 | 162,8 [157,2–174,0] | 3,93 | 0,49 | 2,80 |

Máquina: la misma de Sobel (Intel Core i5-1038NG7 a 2,0 GHz, 4 núcleos
físicos y 8 hilos lógicos, L1d de 48 KiB y L2 de 512 KiB por núcleo, L3 de
6 MiB, 16 GB, macOS, `g++-16 -O2 -fopenmp`, conectada a la corriente). La
carga del sistema estuvo entre 2,3 y 2,7 durante la medición, más alta que en
la de Sobel. Datos crudos en
[`mediciones/gaussiano-localidad.csv`](../mediciones/gaussiano-localidad.csv).

Se hicieron tres rondas completas. Esta es la primera. En la segunda y en la
tercera, los puntos en gris y casi todos los de color quedaron a menos de un
5 % de esta tabla, pero se repitieron los mismos dos puntos anómalos: la
versión anterior a color con 8 hilos y la nueva a color secuencial. Salieron
entre un 20 % y un 85 % más lentos, con tiempos que subían o bajaban de forma
continua de una repetición a la siguiente. En la tercera ronda también se vio
afectada la corrida siguiente, la nueva a color con 1 hilo (un 11 % más
lenta). Siempre eran las corridas que iban justo después de la versión
anterior a color, que reserva 403 MB en cada repetición. Corridos solos, los
dos puntos anómalos dieron 472 y 649 ms, iguales a los de esta tabla, así que
se atribuyen a la máquina liberando memoria y no al filtro.

### Perfil con callgrind

Se usó la misma herramienta y el mismo comando que en el perfil del
gaussiano antes de optimizar
([`mediciones/perfil-gaussiano-antes.txt`](../mediciones/perfil-gaussiano-antes.txt)):
`valgrind --tool=callgrind --cache-sim=yes` sobre
`./motor gaussiano med1024.ppm salida.ppm --secuencial`, con una imagen a
color de 1024x1024 y las mismas cachés simuladas (L1 de 32 KiB y LL de
8 MiB). Callgrind es unas 50 veces más lento que la ejecución normal, así
que no se usa la imagen de 4096. Con 1024 a color, $T$ ocupa 24 MiB, que
tampoco caben en la LL simulada.

Las dos versiones se perfilaron en el mismo contenedor Linux (Debian, g++ 14,
valgrind 3.24), porque valgrind no corre en macOS. El "antes" de ese
contenedor tiene 2.028.860 fallos de lectura en L1, frente a 2.028.917 en el
perfil anterior: el acceso a memoria es el mismo aunque cambie el compilador.

| Contador (programa completo) | Antes | Después | Cambio |
|---|---|---|---|
| Instrucciones (`Ir`) | 707.278.813 | 525.024.710 | −26 % |
| Fallos de lectura en L1 (`D1mr`) | 2.028.860 | 2.038.585 | 0 % |
| Fallos de escritura en L1 (`D1mw`) | 936.915 | 549.645 | −41 % |
| **Fallos de lectura en LL (`DLmr`)** | **450.740** | **7.664** | **−98 %** |
| **Fallos de escritura en LL (`DLmw`)** | **935.866** | **101.963** | **−89 %** |

Evidencia en
[`mediciones/perfil-gaussiano-antes-contenedor.txt`](../mediciones/perfil-gaussiano-antes-contenedor.txt)
y [`mediciones/perfil-gaussiano-despues.txt`](../mediciones/perfil-gaussiano-despues.txt).

**Conclusión del perfil.** Un fallo en la LL es una línea de 64 bytes que va
a memoria principal o viene de ella. La suma de `DLmr` y `DLmw` pasa de 1,39
millones de líneas (89 MB de tráfico con memoria) a 0,11 millones (7 MB):
unas 13 veces menos. Antes, el 87 % de las lecturas que iban a memoria eran
de `pasada_vertical` leyendo $T$; después prácticamente desaparecen. En
cambio, los fallos de lectura en L1 no bajan, porque las cinco filas del
anillo (120 KB con 1024 a color) no caben en los 32 KiB de L1. Lo que cambia
es que ahora se resuelven en L2, a pocos ciclos, en vez de en memoria
principal, a cientos.

### Dónde se concentran los fallos de caché (antes de optimizar)

El perfil de arriba da los totales del programa. Para saber *qué función*
causa los fallos, se perfiló además el gaussiano anterior en otra máquina
(Ubuntu 24.04 sobre WSL2, `g++ 13.3`, valgrind 3.22) con la misma imagen de
1024x1024 a color y la misma caché simulada (L1 de 32 KiB, LL de 8 MiB), y se
leyó el reparto con `callgrind_annotate --show=Ir,D1mr,D1mw,DLmr,DLmw`.
Evidencia en
[`mediciones/perfil-gaussiano-antes.txt`](../mediciones/perfil-gaussiano-antes.txt)
y
[`mediciones/perfil-gaussiano-antes-ll.txt`](../mediciones/perfil-gaussiano-antes-ll.txt)
(dos corridas, con 2.028.917 y 2.028.923 fallos de lectura en L1; la
diferencia de seis fallos entre ellas no cambia nada). Los totales coinciden
con los del contenedor de Debian (2.028.860): el resultado no depende de la
máquina.

| Función | Instrucciones | Fallos de lectura L1 | Fallos de escritura L1 |
|---|---|---|---|
| `pasada_vertical` | 384.814.124 (51,1 %) | **1.964.806 (96,8 %)** | 49.153 (5,3 %) |
| `pasada_horizontal` | 334.492.720 (44,4 %) | 49.156 (2,4 %) | 393.217 (42,0 %) |
| `memset` (poner $T$ en cero) | 31.457.356 (4,2 %) | 6 (0,0 %) | 491.521 (52,5 %) |

Las dos pasadas hacen el mismo cálculo (la vertical ejecuta un 15 % más de
instrucciones), pero la vertical tiene unas 40 veces más fallos de lectura.
Los números se pueden predecir a partir del tamaño de los datos. Con una
línea de caché de 64 B, $T$ (`double`, 3 canales de 1024x1024) ocupa
$1024 \cdot 1024 \cdot 3 \cdot 8 / 64 = 393\,216$ líneas, y la imagen de
entrada o salida, $1024 \cdot 1024 \cdot 3 / 64 = 49\,152$. Una fila de $T$
ocupa 24 KiB, así que las cinco que necesita la pasada vertical suman 120 KiB
y no caben en la L1 de 32 KiB: cada línea de $T$ entra a la L1 cinco veces.

| Dónde | Qué se cuenta | Predicho | Observado |
|---|---|---|---|
| `pasada_vertical`, lecturas L1 | $5 \cdot 393\,216$ | 1.966.080 | 1.964.806 |
| `pasada_horizontal`, lecturas L1 | líneas de la entrada | 49.152 | 49.156 |
| `pasada_horizontal`, escrituras L1 | líneas de $T$ | 393.216 | 393.217 |
| `memset`, escrituras L1 | $T$ más los vectores de entrada y salida | 491.520 | 491.521 |
| `pasada_vertical`, lecturas hasta memoria (LL) | cada línea de $T$ una sola vez | 393.216 | 393.219 |

La última fila confirma, con la caché de último nivel simulada, que la pasada
vertical concentra el tráfico hacia memoria: 393.219 de los 450.709 fallos de
lectura en LL (87,2 %). Cada línea de $T$ viaja a memoria una sola vez, y las
otras cuatro lecturas de esa línea se resuelven en la LL. El perfil de Oliver
en un contenedor Debian (valgrind 3.24, otro compilador) da 393.222 de 450.740
y las mismas conclusiones; su evidencia está en
[`mediciones/perfil-gaussiano-antes-contenedor.txt`](../mediciones/perfil-gaussiano-antes-contenedor.txt).

**Qué número cambió con la optimización.** Los fallos de lectura en L1
(`D1mr`) **no** bajaron (2.028.860 antes, 2.038.585 después), porque las cinco
filas del anillo (120 KB) siguen sin caber en los 32 KiB de L1. Lo que bajó
fue el tráfico hasta la memoria principal: los fallos en la caché de último
nivel pasaron de 1,39 millones de líneas a 0,11 millones. La optimización no
evitó que los datos salieran de la L1, evitó que salieran de la L2.

### Lectura

- **El escalado mejora porque el filtro dejó de depender del ancho de banda
  a memoria.** Antes, con 4 hilos, los cuatro núcleos competían por el mismo
  bus para escribir y leer $T$, y la eficiencia caía a 0,78 en gris y a 0,58
  a color. Después, cada núcleo trabaja sobre su propio anillo en su L2 y la
  eficiencia con 4 hilos es de 0,91 en los dos casos, al nivel de Sobel
  (0,89).
- **A color la mejora es mayor** (2,68 veces con 4 hilos, contra 1,65 en
  gris) porque ahí pesaban más las dos cosas que se quitaron: el tráfico de
  $T$, tres veces mayor, y la puesta en cero de 403 MB en un solo hilo. Esa
  puesta en cero era casi el 20 % del tiempo secuencial, y por la ley de
  Amdahl ($S_\infty = 1/f$) limitaba el speedup con 4 hilos a unos
  $1/(0{,}19 + 0{,}81/4) \approx 2{,}5$: se midió 2,31.
- **No toda la mejora en un hilo es de localidad.** Las instrucciones bajaron
  un 26 % porque ya no hay que poner $T$ en cero, y porque el recorte del
  borde vertical y la posición de cada fila se calculan una vez por fila y no
  una vez por componente. Eso explica parte de la mejora con un hilo
  (1,42 veces en gris). La mejora que crece con los hilos (de 1,40 con 1 hilo
  a 1,69 con 8 en gris, y de 1,67 a 2,80 a color) sí viene del acceso a
  memoria, que es lo que el perfil muestra que cambió.
- **De 4 a 8 hilos se sigue ganando poco** (de 61 a 57 ms en gris), por la
  misma razón que en Sobel: los hilos 5 a 8 son hyperthreading sobre los
  mismos 4 núcleos, no núcleos nuevos.

### Reproducir

```console
$ cd motor
$ make
$ ./generar /tmp/medicion.ppm 4096 4096
$ git worktree add /tmp/antes fd12bb0   # el último commit antes de la optimización
$ make -C /tmp/antes/motor arnes motor
$ bash bench/medir_localidad.sh /tmp/medicion.ppm /tmp/antes/motor/arnes
```
