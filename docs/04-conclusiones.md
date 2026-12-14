# Conclusiones

<!--
  Este archivo recoge lo que ya está medido. Las conclusiones del proyecto
  entero (curvas de speedup de todos los filtros, throughput de los cuatro
  escenarios, costo) dependen de mediciones que todavía no existen y están
  marcadas como PENDIENTE. No se escribe ninguna cifra que no tenga datos
  detrás.
-->

## Lo que ya se puede afirmar

**1. En una reducción, el cuidado está en dónde escribe cada hilo.** Contar el
histograma con un solo arreglo compartido y `omp atomic` es más lento que no
paralelizar: 0,80 de speedup con 8 hilos, y 0,52 con uno. Con un histograma
privado por hilo el mismo cómputo llega a 4,25x con 8 hilos y a una eficiencia
de 0,97 con 2. La suma final de los privados son `hilos x 256` operaciones y
no se nota. Los números y el método están en
[el análisis del motor](./02-motor.md#medición).

**2. Hasta los núcleos físicos el escalado es el que predice Amdahl; después
no.** La fracción secuencial efectiva se mantiene en 0,04 de 2 a 6 hilos y se
triplica a partir de 7. En el Ryzen 5 5600H, 7 hilos tardan más que 6. El punto
de 8 hilos que pide el enunciado queda por encima de los 6 núcleos físicos, así
que su eficiencia (0,53) mide sobre todo cómo se reparte el trabajo entre
hilos que comparten núcleo. Cualquier curva de speedup del motor tiene que
leerse con esa frontera en mente.

**3. Un resultado que se mide una vez no se cree.** Una medición con 9
repeticiones mostró una variante casi el doble de lenta que otra (21 contra 12 ms a
4 hilos); con 21 repeticiones la diferencia desapareció. Las dos primeras corridas de cada punto salen más
lentas y el arnés solo descarta una. Repetir, alternar las variantes y mirar la
distribución completa, no solo la mediana, fue lo que separó un hallazgo de un
artefacto.

**4. El relleno contra el false sharing no se pudo demostrar aquí.** La versión
con `alignas(64)` es entre un 2 y un 5 % más rápida que la que no tiene
relleno, pero esa diferencia ya existe con un solo hilo, donde el false sharing
no puede darse. No se acredita al relleno ninguna mejora medida. Se mantiene
porque cuesta nada y cubre un bloque mal alineado.

**5. La salida paralela es idéntica a la secuencial porque las reducciones son
enteras.** La suma de enteros no depende del orden, así que se puede exigir
igualdad byte a byte y no «parecido». Con reales habría que fijar el orden de
la suma.

**6. Lo que compila y pasa las pruebas no es lo mismo que lo que funciona en
un contenedor.** Un proceso de Python como proceso 1 ignora SIGTERM, que es la
señal con que Kubernetes detiene los pods. Sin manejador, cada pod habría
tardado el periodo de gracia entero (30 s) en terminar, muerto con SIGKILL. La
prueba del contenedor lo comprueba en cada corrida, y es la que atrapa esto: la
compilación y las pruebas del motor no lo ven.

**7. Triplicar las réplicas en GKE no triplicó el throughput.** Con el mismo
lote de 64 imágenes de 1024x1024 y 2 hilos por trabajador, el despachador
(`CONCURRENCIA=8`) procesó 9,92 imágenes/s con 1 réplica y 16,43 con 3: un
factor de 1,66 con el triple de réplicas, es decir, una eficiencia de 0,55 por
réplica. Lo que sí cambió es el tiempo medio del motor por imagen, de 448 ms a
162 ms. Es coherente con que las 8 peticiones simultáneas se disputen los
núcleos de un solo pod, pero no se midió la carga de cada pod, así que es una
hipótesis. Tampoco hay una causa medida para el resto de la distancia al ideal. Es una sola corrida por
escenario, sin repeticiones, así que 1,66 es una cifra de orden de magnitud y
no un valor con margen conocido. Los datos crudos están en
[`mediciones/nube/`](../mediciones/nube/medicion-1-replicas.txt).

**8. En la cadena completa el escalado se detiene en los núcleos físicos, y lo
dominan dos filtros.** En el Mac (4 núcleos físicos, 8 hilos lógicos) la
cadena `gris → gaussiano → sobel → otsu` pasa de 505,3 ms con 1 hilo a 151,7
con 4: speedup 3,33 y eficiencia 0,83. Con 8 hilos tarda 152,5 ms, sin mejora,
y la eficiencia cae a 0,41. Los cuatro filtros se comportan igual (de 3,3 a
3,8 de speedup en 4 y en 8 hilos), lo mismo que ya se vio en la conclusión 2
con otra máquina: pasar de los núcleos físicos no acelera. El gaussiano y
Sobel tardan unos 200 ms con un hilo cada uno y ecualizar y Otsu unos 30, así
que los dos primeros son cerca del 80 % del trabajo de la cadena y son donde
más se gana con más hilos. Los datos están en
[`mediciones/motor.csv`](../mediciones/motor.csv) y la tabla en
[el análisis del motor](./02-motor.md). Ojo: esta medición y la del
histograma (conclusiones 1 y 2) vienen de máquinas distintas (Mac i5 y Ryzen
5 5600H); no se comparan sus tiempos entre sí.

## Lo que falta para cerrar el informe

<!-- PENDIENTE: throughput local con 1 y 4 trabajadores (Persona 1). Con él se completa la tabla de los cuatro escenarios y la comparación entre más hilos por trabajador y más réplicas. Los dos escenarios de GKE ya están en la conclusión 7. -->

<!-- PENDIENTE: el reparto entre réplicas no está verificado. La evidencia guardada no incluye los registros de cada pod, así que no se sabe si la eficiencia de 0,55 de la conclusión 7 viene de un reparto desigual del Service (punto 2 de «Tres puntos a vigilar» en 03-despliegue.md) o de otra causa. El clúster ya está apagado. -->

<!-- PENDIENTE: costo del crédito y evidencia del apagado del clúster (Persona 3). -->

<!-- PENDIENTE: calidad de código con SonarQube (Persona 1). -->
