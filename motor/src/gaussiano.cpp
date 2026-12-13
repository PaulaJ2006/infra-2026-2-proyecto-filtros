#include "filtros.hpp"

#include <omp.h>

#include <cstddef>
#include <vector>

namespace {

// Núcleo binomial [1 4 6 4 1] / 16. Cada peso es un entero entre potencias de
// dos, así que se representa exacto en double: multiplicar y sumar enteros de
// 0 a 255 con estos pesos no introduce ningún error de redondeo.
constexpr int RADIO = 2;
constexpr double K[2 * RADIO + 1] = {1.0 / 16, 4.0 / 16, 6.0 / 16, 4.0 / 16, 1.0 / 16};

constexpr int FILAS_ANILLO = 2 * RADIO + 1;

Imagen como(const Imagen& e) {
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = e.canales;
    s.datos.resize(e.datos.size());
    return s;
}

// Primera pasada sobre una sola fila: T(x, y) = sum_i k_i * I(x + i, y), en
// double. Escribe la fila y de T en `fila_t`.
void fila_horizontal(const Imagen& e, int y, double* fila_t) {
    for (int x = 0; x < e.ancho; ++x) {
        for (int c = 0; c < e.canales; ++c) {
            double suma = 0.0;
            for (int i = -RADIO; i <= RADIO; ++i) {
                suma += K[i + RADIO] * e.en(recortar(x + i, e.ancho), y, c);
            }
            fila_t[static_cast<std::size_t>(x) * e.canales + c] = suma;
        }
    }
}

// Las dos pasadas fusionadas (optimización de localidad).
//
// La versión anterior guardaba T completa: un double por componente, ocho
// veces la imagen (unos 400 MB con la de 4096x4096 a color). La pasada
// vertical leía de ahí cinco filas por cada fila de salida, y como T no cabe
// en ninguna caché, cada fila de T salía a memoria al escribirla y volvía a
// entrar al leerla.
//
// Aquí cada hilo guarda solo las cinco filas de T que necesita la fila de
// salida que está calculando, en un anillo: la fila virtual v (sin recortar)
// vive en la ranura v mod 5. Para la fila de salida y hacen falta las filas
// virtuales y-2 .. y+2, que son cinco consecutivas y caen en ranuras
// distintas. Al avanzar a y+1 solo se calcula la fila y+3, que reemplaza a la
// y-2, que ya no se usa. El anillo mide 5 filas de T (160 KB con la imagen
// gris de 4096 de ancho) y se queda en la caché L2 del núcleo.
//
// Cada hilo recibe un bloque de filas consecutivas, el mismo reparto que
// schedule(static), y calcula por su cuenta las 4 filas de T del borde de su
// bloque (2 arriba y 2 abajo) que en la versión anterior calculaba el hilo
// vecino. Es un 4/(filas del bloque) de trabajo extra: menos del 1 % con 4096
// filas y 8 hilos.
//
// Cada valor de T y cada suma vertical se calculan con las mismas
// operaciones, en el mismo orden, que antes: la salida es idéntica byte a byte.
void gaussiano_fusionado(const Imagen& e, Imagen& s, bool paralelo) {
    const std::size_t ancho_fila = static_cast<std::size_t>(e.ancho) * e.canales;

    #pragma omp parallel if (paralelo)
    {
        const int hilos = omp_get_num_threads();
        const int id = omp_get_thread_num();
        const int desde = static_cast<int>(static_cast<long long>(e.alto) * id / hilos);
        const int hasta = static_cast<int>(static_cast<long long>(e.alto) * (id + 1) / hilos);

        if (desde < hasta) {
            std::vector<double> anillo(FILAS_ANILLO * ancho_fila);
            // Ranura de la fila virtual v; v puede ser negativa en el borde.
            auto ranura = [&](int v) {
                const int r = ((v % FILAS_ANILLO) + FILAS_ANILLO) % FILAS_ANILLO;
                return anillo.data() + r * ancho_fila;
            };

            // Las cuatro primeras filas que necesita la fila `desde`.
            for (int v = desde - RADIO; v < desde + RADIO; ++v) {
                fila_horizontal(e, recortar(v, e.alto), ranura(v));
            }

            for (int y = desde; y < hasta; ++y) {
                fila_horizontal(e, recortar(y + RADIO, e.alto), ranura(y + RADIO));
                // Las cinco filas de T que lee esta fila de salida, de y-2 a y+2.
                const double* filas[FILAS_ANILLO];
                for (int j = -RADIO; j <= RADIO; ++j) filas[j + RADIO] = ranura(y + j);
                // Segunda pasada: O(x, y) = redondeo(sum_j k_j * T(x, y + j)).
                for (int x = 0; x < e.ancho; ++x) {
                    for (int c = 0; c < e.canales; ++c) {
                        const std::size_t k = static_cast<std::size_t>(x) * e.canales + c;
                        double suma = 0.0;
                        for (int j = -RADIO; j <= RADIO; ++j) {
                            suma += K[j + RADIO] * filas[j + RADIO][k];
                        }
                        s.poner(x, y, c, redondear(suma));
                    }
                }
            }
        }
    }
}

Imagen gaussiano_con(const Imagen& e, bool paralelo) {
    Imagen s = como(e);
    gaussiano_fusionado(e, s, paralelo);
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