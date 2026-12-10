#include "filtros.hpp"

#include <cstddef>
#include <vector>

namespace {

// Núcleo binomial [1 4 6 4 1] / 16. Cada peso es un entero entre potencias de
// dos, así que se representa exacto en double: multiplicar y sumar enteros de
// 0 a 255 con estos pesos no introduce ningún error de redondeo.
constexpr int RADIO = 2;
constexpr double K[2 * RADIO + 1] = {1.0 / 16, 4.0 / 16, 6.0 / 16, 4.0 / 16, 1.0 / 16};

// Posición de (x, y, c) en un arreglo con la misma forma que la imagen. Sirve
// para la imagen intermedia T, que no es una Imagen porque guarda double.
inline std::size_t indice(const Imagen& e, int x, int y, int c) {
    return (static_cast<std::size_t>(y) * e.ancho + x) * e.canales + c;
}

Imagen como(const Imagen& e) {
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = e.canales;
    s.datos.resize(e.datos.size());
    return s;
}

// Primera pasada: T(x, y) = sum_i k_i * I(x + i, y). Se queda en double.
void pasada_horizontal(const Imagen& e, std::vector<double>& t, bool paralelo) {
    // Cada fila de T depende solo de la misma fila de la entrada: se reparte
    // por filas, que es el orden en que está la imagen en memoria.
    #pragma omp parallel for schedule(static) if (paralelo)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            for (int c = 0; c < e.canales; ++c) {
                double suma = 0.0;
                for (int i = -RADIO; i <= RADIO; ++i) {
                    suma += K[i + RADIO] * e.en(recortar(x + i, e.ancho), y, c);
                }
                t[indice(e, x, y, c)] = suma;
            }
        }
    }
}

// Segunda pasada: O(x, y) = redondeo(sum_j k_j * T(x, y + j)).
void pasada_vertical(const Imagen& e, const std::vector<double>& t, Imagen& s, bool paralelo) {
    // Cada fila de salida lee cinco filas de T, pero escribe solo la suya:
    // los hilos no se pisan. La primera pasada ya terminó para todos los
    // hilos (el parallel for termina con una barrera), así que T está completa.
    #pragma omp parallel for schedule(static) if (paralelo)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            for (int c = 0; c < e.canales; ++c) {
                double suma = 0.0;
                for (int j = -RADIO; j <= RADIO; ++j) {
                    suma += K[j + RADIO] * t[indice(e, x, recortar(y + j, e.alto), c)];
                }
                s.poner(x, y, c, redondear(suma));
            }
        }
    }
}

Imagen gaussiano_con(const Imagen& e, bool paralelo) {
    std::vector<double> t(e.datos.size());
    Imagen s = como(e);
    pasada_horizontal(e, t, paralelo);
    pasada_vertical(e, t, s, paralelo);
    return s;
}

}  // namespace

Imagen gaussiano_secuencial(const Imagen& e) { return gaussiano_con(e, false); }

Imagen gaussiano_paralelo(const Imagen& e) { return gaussiano_con(e, true); }

// Forma directa: una sola pasada con la máscara de 5x5 (25 productos por
// píxel). Solo existe para compararla con la separable: mismo resultado, más
// trabajo.
Imagen gaussiano_directo(const Imagen& e) {
    Imagen s = como(e);
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            for (int c = 0; c < e.canales; ++c) {
                double suma = 0.0;
                for (int j = -RADIO; j <= RADIO; ++j) {
                    const int fila = recortar(y + j, e.alto);
                    for (int i = -RADIO; i <= RADIO; ++i) {
                        suma += K[j + RADIO] * K[i + RADIO] *
                                e.en(recortar(x + i, e.ancho), fila, c);
                    }
                }
                s.poner(x, y, c, redondear(suma));
            }
        }
    }
    return s;
}