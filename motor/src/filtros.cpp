#include "filtros.hpp"

#include <cmath>
#include <cstdint>
#include <stdexcept>

Imagen gris_secuencial(const Imagen& e) {
    if (e.canales != 3) throw std::runtime_error("gris espera una imagen de tres canales");
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = 1;
    s.datos.resize(static_cast<std::size_t>(e.ancho) * e.alto);
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            const double v = 0.299 * e.en(x, y, 0) + 0.587 * e.en(x, y, 1) + 0.114 * e.en(x, y, 2);
            s.poner(x, y, 0, redondear(v));
        }
    }
    return s;
}

Imagen gris_paralelo(const Imagen& e) {
    if (e.canales != 3) throw std::runtime_error("gris espera una imagen de tres canales");
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = 1;
    s.datos.resize(static_cast<std::size_t>(e.ancho) * e.alto);
    // Cada fila es independiente de las demás: no hay nada que compartir
    // entre hilos ni dependencias entre iteraciones.
    #pragma omp parallel for schedule(static)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            const double v = 0.299 * e.en(x, y, 0) + 0.587 * e.en(x, y, 1) + 0.114 * e.en(x, y, 2);
            s.poner(x, y, 0, redondear(v));
        }
    }
    return s;
}

namespace {

// El promedio de la vecindad de 3x3 de un canal, con las coordenadas
// recortadas al rectángulo de la imagen.
double promedio_vecindad(const Imagen& e, int x, int y, int c) {
    double suma = 0.0;
    for (int j = -1; j <= 1; ++j) {
        const int fila = recortar(y + j, e.alto);
        for (int i = -1; i <= 1; ++i) {
            suma += e.en(recortar(x + i, e.ancho), fila, c);
        }
    }
    return suma / 9.0;
}

}  // namespace

Imagen caja_secuencial(const Imagen& e) {
    Imagen s = e;
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            for (int c = 0; c < e.canales; ++c) {
                s.poner(x, y, c, redondear(promedio_vecindad(e, x, y, c)));
            }
        }
    }
    return s;
}

Imagen caja_paralelo(const Imagen& e) {
    Imagen s = e;
    // El ciclo externo recorre filas y el interno columnas, que es el orden
    // en que la imagen está en memoria. Repartir por filas deja a cada hilo
    // con una banda contigua.
    #pragma omp parallel for schedule(static)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            for (int c = 0; c < e.canales; ++c) {
                s.poner(x, y, c, redondear(promedio_vecindad(e, x, y, c)));
            }
        }
    }
    return s;
}


namespace {

// Magnitud del gradiente en (x, y): gx y gy en una sola lectura de la
// vecindad 3x3, con bordes recortados.
//
//        -1 0 1            -1 -2 -1
//   Gx = -2 0 2       Gy =  0  0  0
//        -1 0 1             1  2  1
unsigned char magnitud_sobel(const Imagen& e, int x, int y) {
    const int fila_arriba = recortar(y - 1, e.alto);
    const int fila_abajo = recortar(y + 1, e.alto);
    const int col_izq = recortar(x - 1, e.ancho);
    const int col_der = recortar(x + 1, e.ancho);

    const double a = e.en(col_izq, fila_arriba, 0);
    const double b = e.en(x, fila_arriba, 0);
    const double c = e.en(col_der, fila_arriba, 0);
    const double d = e.en(col_izq, y, 0);
    const double f = e.en(col_der, y, 0);
    const double g = e.en(col_izq, fila_abajo, 0);
    const double h = e.en(x, fila_abajo, 0);
    const double i = e.en(col_der, fila_abajo, 0);

    const double gx = (c + 2.0 * f + i) - (a + 2.0 * d + g);
    const double gy = (g + 2.0 * h + i) - (a + 2.0 * b + c);
    return redondear(std::sqrt(gx * gx + gy * gy));
}

Imagen lienzo_sobel(const Imagen& e) {
    if (e.canales != 1) throw std::runtime_error("sobel espera una imagen de un canal");
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = 1;
    s.datos.resize(static_cast<std::size_t>(e.ancho) * e.alto);
    return s;
}

}  // namespace

Imagen sobel_secuencial(const Imagen& e) {
    Imagen s = lienzo_sobel(e);
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            s.poner(x, y, 0, magnitud_sobel(e, x, y));
        }
    }
    return s;
}

Imagen sobel_paralelo(const Imagen& e) {
    Imagen s = lienzo_sobel(e);
    // Filas independientes; bandas contiguas por hilo y costo uniforme por píxel.
    #pragma omp parallel for schedule(static)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            s.poner(x, y, 0, magnitud_sobel(e, x, y));
        }
    }
    return s;
}

namespace {

// Devuelve el umbral t* que maximiza la varianza entre clases.

int umbral_otsu(const Histograma& h, std::uint64_t n) {
    double suma_total = 0.0;
    for (int v = 0; v < 256; ++v) {
        suma_total += v * h[v];
    }

    std::uint64_t peso0 = 0;
    double suma0 = 0.0;
    double mejor_varianza = -1.0;
    int mejor_t = 0;

    for (int t = 0; t < 255; ++t) {
        peso0 += h[t];
        suma0 += static_cast<double>(t) * static_cast<double>(h[t]);

        if (peso0 == 0) continue;

        const std::uint64_t peso1 = n - peso0;


        if (peso1 == 0) break;

        const double w0 = static_cast<double>(peso0) / static_cast<double>(n);
        const double w1 = static_cast<double>(peso1) / static_cast<double>(n);
        const double mu0 = suma0 / static_cast<double>(peso0);
        const double mu1 = (suma_total - suma0) / static_cast<double>(peso1);
        const double dif = mu0 - mu1;
        const double varianza = w0 * w1 * dif * dif;

        if (varianza > mejor_varianza) {
            mejor_varianza = varianza;
            mejor_t = t;
        }
    }
    return mejor_t;
}

}  // namespace

Imagen otsu_secuencial(const Imagen& e) {
    if (e.canales != 1) throw std::runtime_error("otsu espera una imagen de un canal");
    const Histograma h = histograma_secuencial(e);
    const std::uint64_t n = static_cast<std::uint64_t>(e.ancho) * e.alto;
    const int t = umbral_otsu(h, n);
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = 1;
    s.datos.resize(static_cast<std::size_t>(e.ancho) * e.alto);
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            const unsigned char pixel = e.en(x, y, 0);
            s.poner(x, y, 0, pixel <= t ? 0:255 );
        }
    }
    return s;
}

Imagen otsu_paralelo(const Imagen& e) {
    if (e.canales != 1) throw std::runtime_error("otsu espera una imagen de un canal");
    const Histograma h = histograma_paralelo(e);
    const std::uint64_t n = static_cast<std::uint64_t>(e.ancho) * e.alto;
    const int t = umbral_otsu(h, n);
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = 1;
    s.datos.resize(static_cast<std::size_t>(e.ancho) * e.alto);
    #pragma omp parallel for schedule(static)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            const unsigned char pixel = e.en(x, y, 0);
            s.poner(x, y, 0, pixel <= t ? 0 : 255);
        }
    }
    return s;
}