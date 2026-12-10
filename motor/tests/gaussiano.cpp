// Comprueba tres cosas del gaussiano: que la forma separable da exactamente lo
// mismo que la directa de 5x5, que la versión paralela es idéntica a la
// secuencial con distinto número de hilos, y que una imagen de un solo valor
// no cambia. Las imágenes son chicas y de tamaños raros a propósito: así los
// bordes pesan mucho y se prueban de verdad.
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

// Bytes pseudoaleatorios con un generador congruencial fijo: la imagen es la
// misma en cada corrida.
Imagen imagen_de_prueba(int ancho, int alto, int canales) {
    Imagen e;
    e.ancho = ancho;
    e.alto = alto;
    e.canales = canales;
    e.datos.resize(static_cast<std::size_t>(ancho) * alto * canales);
    std::uint32_t estado = 987654321u;
    for (unsigned char& p : e.datos) {
        estado = estado * 1664525u + 1013904223u;
        p = static_cast<unsigned char>(estado >> 24);
    }
    return e;
}

}  // namespace

int main() {
    const int tamanos[][2] = {{1, 1}, {2, 3}, {5, 5}, {37, 29}, {64, 64}};
    for (int canales : {1, 3}) {
        for (const auto& t : tamanos) {
            const Imagen e = imagen_de_prueba(t[0], t[1], canales);
            const std::string que = std::to_string(t[0]) + "x" + std::to_string(t[1]) + ", " +
                                    std::to_string(canales) + " canal(es)";
            const Imagen sec = gaussiano_secuencial(e);
            revisar("separable igual a la directa 5x5, " + que,
                    sec.datos == gaussiano_directo(e).datos);
            for (int hilos : {1, 2, 8}) {
                omp_set_num_threads(hilos);
                revisar("paralelo idéntico al secuencial con " + std::to_string(hilos) +
                            " hilo(s), " + que,
                        gaussiano_paralelo(e).datos == sec.datos);
            }
        }
    }

    Imagen plana = imagen_de_prueba(40, 30, 3);
    for (unsigned char& p : plana.datos) p = 77;
    revisar("una imagen de un solo valor queda igual",
            gaussiano_secuencial(plana).datos == plana.datos);

    std::cout << "\n";
    std::cout << (fallos == 0 ? "todas las pruebas de gaussiano pasaron"
                              : std::to_string(fallos) + " prueba(s) de gaussiano fallaron")
              << "\n";
    return fallos;
}