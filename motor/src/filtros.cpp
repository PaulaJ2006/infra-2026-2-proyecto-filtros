#include "filtros.hpp"

#include <cmath>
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

Imagen gaussiano_secuencial(const Imagen&) {
    throw std::runtime_error("gaussiano: sin implementar");
}

Imagen gaussiano_paralelo(const Imagen&) {
    throw std::runtime_error("gaussiano: sin implementar");
}

namespace {

// Magnitud del gradiente en (x, y). Las dos máscaras comparten la misma
// vecindad de 3x3, así que se lee una sola vez y gx y gy se acumulan en el
// mismo recorrido; aplicarlas en dos pasadas leería cada vecino dos veces.
//
//        -1 0 1            -1 -2 -1
//   Gx = -2 0 2       Gy =  0  0  0
//        -1 0 1             1  2  1
//
// Las filas y columnas fuera de la imagen se recortan al borde, igual que en
// la caja. La magnitud se redondea al final y redondear() satura a 255.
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
    // Es un stencil: cada salida lee la vecindad de la entrada y escribe solo
    // su propio píxel, así que las filas son independientes. Se reparten las
    // filas, no las columnas, porque la imagen está guardada por filas: cada
    // hilo recorre una banda contigua en memoria y solo comparte con el
    // vecino las filas del borde de su banda, que se leen y nunca se
    // escriben. El costo por píxel es el mismo en toda la imagen, así que el
    // reparto estático en bloques iguales no deja hilos esperando.
    #pragma omp parallel for schedule(static)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            s.poner(x, y, 0, magnitud_sobel(e, x, y));
        }
    }
    return s;
}

Imagen otsu_secuencial(const Imagen&) {
    throw std::runtime_error("otsu: sin implementar");
}

Imagen otsu_paralelo(const Imagen&) {
    throw std::runtime_error("otsu: sin implementar");
}
