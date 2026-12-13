CXX      ?= g++
CXXFLAGS ?= -std=c++17 -O2 -Wall -Wextra -fopenmp
BIN      := motor comparar generar arnes histogramas gaussianos

all: $(BIN)

motor: src/main.cpp src/filtros.cpp src/histograma.cpp src/imagen.cpp src/gaussiano.cpp
	$(CXX) $(CXXFLAGS) -Isrc -o $@ $^

comparar: tests/comparar.cpp
	$(CXX) $(CXXFLAGS) -Isrc -o $@ $^

generar: bench/generar.cpp src/imagen.cpp
	$(CXX) $(CXXFLAGS) -Isrc -o $@ $^

arnes: bench/arnes.cpp src/filtros.cpp src/histograma.cpp src/imagen.cpp src/gaussiano.cpp
	$(CXX) $(CXXFLAGS) -Isrc -o $@ $^

histogramas: tests/histogramas.cpp src/filtros.cpp src/histograma.cpp src/imagen.cpp
	$(CXX) $(CXXFLAGS) -Isrc -o $@ $^

gaussianos: tests/gaussiano.cpp src/gaussiano.cpp src/imagen.cpp
	$(CXX) $(CXXFLAGS) -Isrc -o $@ $^

pruebas: all
	bash tests/pruebas.sh

# El flujo de Actions y el enunciado lo llaman test; es el mismo conjunto.
test: pruebas

clean:
	rm -f $(BIN)

.PHONY: all pruebas test clean
