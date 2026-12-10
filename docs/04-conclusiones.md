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

## Lo que falta para cerrar el informe

<!-- PENDIENTE: curvas de speedup de los cuatro filtros con la línea ideal (`mediciones/motor.csv` y su gráfica), cuando estén fusionados gaussiano, Sobel y Otsu. -->

<!-- PENDIENTE: throughput de los cuatro escenarios (local con 1 y 4 trabajadores, GKE con 1 y 3 réplicas) y la comparación entre más hilos por trabajador y más réplicas. -->

<!-- PENDIENTE: confirmar con el despachador real que el reparto entre réplicas del Service es parejo (ver el punto 2 de «Tres puntos a vigilar» en 03-despliegue.md). -->

<!-- PENDIENTE: costo del crédito y evidencia del apagado del clúster (Persona 3). -->

<!-- PENDIENTE: calidad de código con SonarQube (Persona 1). -->

<!-- PENDIENTE: primera corrida en verde de `probar` en GitHub Actions y salida de `kubectl get job,pvc` en el clúster. -->
