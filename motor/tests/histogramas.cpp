// Comprueba que las cuatro formas de contar el histograma dan lo mismo, y que
// las cuatro ecualizaciones paralelas son idénticas a la secuencial, con
// distinto número de hilos. Corre dentro del proceso para poder fijar los
// hilos con omp_set_num_threads sin depender del entorno.
#include "filtros.hpp"
#include "imagen.hpp"

#include <omp.h>

#include <cstdint>
#include <iostream>
#include <string>

namespace {

int fallos = 0;

void revisar(const std::string& nombre, bool bien) {
    std::cout << (bien ? "  ok    " : "  FALLA ") << nombre << "\n";
    if (!bien) ++fallos;
}

// Una imagen de un canal con valores de poco contraste (60 a 139) y una
// distribución desigual, para que la ecualización tenga trabajo que hacer.
// El generador congruencial es fijo: la imagen es la misma en cada corrida.
Imagen imagen_de_prueba(int ancho, int alto) {
    Imagen e;
    e.ancho = ancho;
    e.alto = alto;
    e.canales = 1;
    e.datos.resize(static_cast<std::size_t>(ancho) * alto);
    std::uint32_t estado = 12345u;
    for (unsigned char& p : e.datos) {
        estado = estado * 1664525u + 1013904223u;
        const unsigned a = (estado >> 16) & 0xFFu;
        p = static_cast<unsigned char>(60 + (a * a >> 10) % 80);
    }
    return e;
}

}  // namespace

int main() {
    const Imagen e = imagen_de_prueba(512, 512);
    const std::uint64_t n = static_cast<std::uint64_t>(e.ancho) * e.alto;

    std::cout << "Histograma:\n";
    const Histograma ref = histograma_secuencial(e);
    std::uint64_t suma = 0;
    for (std::uint64_t c : ref) suma += c;
    revisar("la suma de los contadores es el número de píxeles", suma == n);

    for (int hilos : {1, 2, 8}) {
        omp_set_num_threads(hilos);
        const std::string con = " con " + std::to_string(hilos) + " hilo(s)";
        revisar("atomico igual al secuencial" + con, histograma_atomico(e) == ref);
        revisar("sin_relleno igual al secuencial" + con, histograma_sin_relleno(e) == ref);
        revisar("paralelo igual al secuencial" + con, histograma_paralelo(e) == ref);
    }

    std::cout << "Ecualización:\n";
    const Imagen sec = ecualizar_secuencial(e);
    for (int hilos : {1, 2, 8}) {
        omp_set_num_threads(hilos);
        const std::string con = " con " + std::to_string(hilos) + " hilo(s)";
        revisar("paralelo idéntico byte a byte" + con, ecualizar_paralelo(e).datos == sec.datos);
        revisar("atomico idéntico byte a byte" + con,
                ecualizar_paralelo_atomico(e).datos == sec.datos);
        revisar("sin_relleno idéntico byte a byte" + con,
                ecualizar_paralelo_sin_relleno(e).datos == sec.datos);
    }
    unsigned char menor = 255, mayor = 0;
    for (unsigned char p : sec.datos) {
        if (p < menor) menor = p;
        if (p > mayor) mayor = p;
    }
    revisar("el contraste se estira a todo el rango (0 y 255)", menor == 0 && mayor == 255);

    std::cout << "Casos límite:\n";
    Imagen plana = e;
    for (unsigned char& p : plana.datos) p = 77;
    revisar("una imagen de un solo valor se devuelve igual",
            ecualizar_secuencial(plana).datos == plana.datos &&
                ecualizar_paralelo(plana).datos == plana.datos);
    Imagen color = e;
    color.canales = 3;
    color.datos.resize(e.datos.size() * 3);
    bool rechazada = false;
    try {
        ecualizar_secuencial(color);
    } catch (const std::exception&) {
        rechazada = true;
    }
    revisar("una imagen de tres canales se rechaza", rechazada);

    std::cout << "\n";
    if (fallos == 0) {
        std::cout << "todas las pruebas de histograma pasaron\n";
    } else {
        std::cout << fallos << " prueba(s) de histograma fallaron\n";
    }
    return fallos;
}
