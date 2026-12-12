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
