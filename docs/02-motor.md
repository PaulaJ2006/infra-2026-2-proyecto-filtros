# El motor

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
