#ifndef FILTROS_HPP
#define FILTROS_HPP

#include "imagen.hpp"

#include <array>
#include <cstdint>

// Escala de grises con la ponderación BT.601. Entra un PPM de color y sale
// un PGM de un canal. Cada píxel de salida depende solo del píxel de entrada
// en la misma posición.
Imagen gris_secuencial(const Imagen& e);
Imagen gris_paralelo(const Imagen& e);

// Desenfoque de caja: cada píxel pasa a ser el promedio de los nueve de su
// vecindad de 3x3. Trabaja igual sobre uno o tres canales.
Imagen caja_secuencial(const Imagen& e);
Imagen caja_paralelo(const Imagen& e);

// Desenfoque gaussiano separable con el núcleo binomial [1 4 6 4 1]/16, en
// una pasada horizontal y otra vertical sobre el resultado intermedio.
Imagen gaussiano_secuencial(const Imagen& e);
Imagen gaussiano_paralelo(const Imagen& e);
Imagen gaussiano_directo(const Imagen& e);

// Magnitud del gradiente de Sobel sobre una imagen de un canal.
Imagen sobel_secuencial(const Imagen& e);
Imagen sobel_paralelo(const Imagen& e);

// Umbral de Otsu: busca el umbral que maximiza la varianza entre clases del
// histograma y binariza con él.
Imagen otsu_secuencial(const Imagen& e);
Imagen otsu_paralelo(const Imagen& e);

// ---------------------------------------------------------------------------
// Histograma y ecualización (implementados en histograma.cpp)
// ---------------------------------------------------------------------------

// h[v] es cuántos píxeles de la imagen valen v. Los contadores son enteros de
// 64 bits: con una imagen de 4096x4096 (16,7 millones de píxeles) uno de 32
// bits alcanzaría, pero el margen no cuesta nada y evita desbordes en lotes
// más grandes.
using Histograma = std::array<std::uint64_t, 256>;

// Todas las versiones piden una imagen de un canal y devuelven exactamente el
// mismo histograma, porque cuentan enteros y la suma no depende del orden.
//
//  - secuencial: un solo hilo, la referencia.
//  - atomico:    un arreglo compartido y un `omp atomic` por píxel. Es la
//                versión que serializa; existe para medir la diferencia.
//  - sin_relleno: un histograma privado por hilo, contiguos en un solo
//                arreglo y sin alinear.
//  - paralelo:   un histograma privado por hilo, cada uno alineado a una
//                línea de caché de 64 B. Es la que usan los filtros.
// Otsu reutiliza `histograma_secuencial` o `histograma_paralelo`.
Histograma histograma_secuencial(const Imagen& e);
Histograma histograma_atomico(const Imagen& e);
Histograma histograma_sin_relleno(const Imagen& e);
Histograma histograma_paralelo(const Imagen& e);

// Ecualización: redistribuye las intensidades con el histograma acumulado,
//   O = redondeo((c(I) - cmin) / (N - cmin) * 255).
// Una imagen de un solo valor (N == cmin) no tiene nada que redistribuir y se
// devuelve igual. Las cuatro versiones paralelas solo cambian cómo se cuenta
// el histograma; la tabla y la aplicación son las mismas, así que las salidas
// son idénticas byte a byte.
Imagen ecualizar_secuencial(const Imagen& e);
Imagen ecualizar_paralelo(const Imagen& e);
Imagen ecualizar_paralelo_atomico(const Imagen& e);
Imagen ecualizar_paralelo_sin_relleno(const Imagen& e);

#endif
