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
