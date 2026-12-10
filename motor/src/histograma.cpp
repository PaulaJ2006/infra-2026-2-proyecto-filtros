#include "filtros.hpp"

#include <omp.h>

#include <stdexcept>
#include <string>
#include <vector>

namespace {

constexpr int NIVELES = 256;

void exigir_un_canal(const Imagen& e, const char* quien) {
    if (e.canales != 1) {
        throw std::runtime_error(std::string(quien) + " espera una imagen de un canal");
    }
}

// Un histograma privado de un hilo. `alignas(64)` hace que cada uno empiece
// en una línea de caché propia. Con 256 contadores de 8 bytes ocupa 2048 B,
// que ya es múltiplo de 64: el relleno no hace falta por el tamaño, sino por
// el comienzo, porque el reservador de memoria solo garantiza 16 B y el
// primer y el último histograma contiguos podrían compartir una línea con el
// vecino.
struct alignas(64) HistoPrivado {
    std::uint64_t h[NIVELES];
};

Histograma sumar(const HistoPrivado* privados, int cuantos) {
    Histograma total{};
    for (int t = 0; t < cuantos; ++t) {
        for (int v = 0; v < NIVELES; ++v) total[v] += privados[t].h[v];
    }
    return total;
}

// La tabla que lleva cada nivel de entrada a su nivel ecualizado.
using Tabla = std::array<unsigned char, NIVELES>;

Tabla tabla_de_ecualizacion(const Histograma& h, std::uint64_t n) {
    Tabla tabla;
    // cmin es el acumulado en el primer nivel que tiene píxeles.
    std::uint64_t acumulado = 0;
    std::uint64_t cmin = 0;
    for (int v = 0; v < NIVELES; ++v) {
        if (h[v] != 0) {
            cmin = h[v];
            break;
        }
    }
    if (n == cmin) {
        // Un solo nivel en toda la imagen: no hay contraste que levantar.
        for (int v = 0; v < NIVELES; ++v) tabla[v] = static_cast<unsigned char>(v);
        return tabla;
    }
    for (int v = 0; v < NIVELES; ++v) {
        acumulado += h[v];
        // Se multiplica antes de dividir: el numerador es un entero exacto en
        // double, así que un resultado que cae justo en .5 se redondea hacia
        // arriba como pide la convención, sin el error de una fracción previa.
        // Los niveles sin píxeles quedan por debajo de cmin y saturan a 0.
        const double num = static_cast<double>(acumulado) - static_cast<double>(cmin);
        tabla[v] = redondear(num * 255.0 / static_cast<double>(n - cmin));
    }
    return tabla;
}

Imagen aplicar_tabla(const Imagen& e, const Tabla& tabla, bool paralelo) {
    Imagen s;
    s.ancho = e.ancho;
    s.alto = e.alto;
    s.canales = 1;
    s.datos.resize(e.datos.size());
    // Map puro: cada píxel de salida depende solo del de entrada. Se reparte
    // por filas, que es el orden en que la imagen está en memoria.
    #pragma omp parallel for schedule(static) if (paralelo)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            s.poner(x, y, 0, tabla[e.en(x, y, 0)]);
        }
    }
    return s;
}

using ContarHistograma = Histograma (*)(const Imagen&);

Imagen ecualizar_con(const Imagen& e, ContarHistograma contar, bool paralelo) {
    const Histograma h = contar(e);
    const std::uint64_t n = static_cast<std::uint64_t>(e.ancho) * e.alto;
    return aplicar_tabla(e, tabla_de_ecualizacion(h, n), paralelo);
}

}  // namespace

Histograma histograma_secuencial(const Imagen& e) {
    exigir_un_canal(e, "histograma");
    Histograma h{};
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) ++h[e.en(x, y, 0)];
    }
    return h;
}

Histograma histograma_atomico(const Imagen& e) {
    exigir_un_canal(e, "histograma");
    Histograma h{};
    // Todos los hilos escriben sobre los mismos 256 contadores: cada
    // incremento tiene que ser indivisible, y eso los pone en fila.
    #pragma omp parallel for schedule(static)
    for (int y = 0; y < e.alto; ++y) {
        for (int x = 0; x < e.ancho; ++x) {
            const unsigned char v = e.en(x, y, 0);
            #pragma omp atomic
            ++h[v];
        }
    }
    return h;
}

Histograma histograma_sin_relleno(const Imagen& e) {
    exigir_un_canal(e, "histograma");
    const int hilos = omp_get_max_threads();
    // Todos los histogramas privados en un solo arreglo, uno tras otro.
    std::vector<std::uint64_t> planos(static_cast<std::size_t>(hilos) * NIVELES, 0);
    #pragma omp parallel
    {
        std::uint64_t* mio = planos.data() + static_cast<std::size_t>(omp_get_thread_num()) * NIVELES;
        #pragma omp for schedule(static)
        for (int y = 0; y < e.alto; ++y) {
            for (int x = 0; x < e.ancho; ++x) ++mio[e.en(x, y, 0)];
        }
    }
    Histograma total{};
    for (int t = 0; t < hilos; ++t) {
        for (int v = 0; v < NIVELES; ++v) total[v] += planos[static_cast<std::size_t>(t) * NIVELES + v];
    }
    return total;
}

Histograma histograma_paralelo(const Imagen& e) {
    exigir_un_canal(e, "histograma");
    const int hilos = omp_get_max_threads();
    std::vector<HistoPrivado> privados(static_cast<std::size_t>(hilos));
    for (HistoPrivado& p : privados) {
        for (std::uint64_t& c : p.h) c = 0;
    }
    #pragma omp parallel
    {
        HistoPrivado& mio = privados[static_cast<std::size_t>(omp_get_thread_num())];
        #pragma omp for schedule(static)
        for (int y = 0; y < e.alto; ++y) {
            for (int x = 0; x < e.ancho; ++x) ++mio.h[e.en(x, y, 0)];
        }
    }
    // La suma de los privados es secuencial: son hilos x 256 sumas, nada
    // frente a los 16,7 millones de píxeles que ya se repartieron.
    return sumar(privados.data(), hilos);
}

Imagen ecualizar_secuencial(const Imagen& e) {
    exigir_un_canal(e, "ecualizar");
    return ecualizar_con(e, histograma_secuencial, false);
}

Imagen ecualizar_paralelo(const Imagen& e) {
    exigir_un_canal(e, "ecualizar");
    return ecualizar_con(e, histograma_paralelo, true);
}

Imagen ecualizar_paralelo_atomico(const Imagen& e) {
    exigir_un_canal(e, "ecualizar");
    return ecualizar_con(e, histograma_atomico, true);
}

Imagen ecualizar_paralelo_sin_relleno(const Imagen& e) {
    exigir_un_canal(e, "ecualizar");
    return ecualizar_con(e, histograma_sin_relleno, true);
}
