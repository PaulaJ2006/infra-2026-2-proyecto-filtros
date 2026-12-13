"""Calcula aparte la ecualización esperada, sin compartir código con el motor.

Se usó para escribir tests/datos/ecualizada.pgm a partir de
tests/datos/contraste_bajo.pgm:

    python3 tests/referencia_ecualizar.py tests/datos/contraste_bajo.pgm tests/datos/ecualizada.pgm

La entrada (8x4, valores entre 100 y 131) se escribió a mano con esos niveles
repetidos de forma desigual. Aquí el redondeo es entero y exacto: con
num = c(v) - cmin y den = N - cmin, el redondeo al más cercano con los empates
hacia arriba de num*255/den es (2*num*255 + den) // (2*den). El motor, en
cambio, lo hace en double con redondear(); que coincidan byte a byte dice que
las dos formas de leer la definición dan lo mismo.
"""

import sys


def leer_pgm(ruta):
    with open(ruta, "rb") as f:
        datos = f.read()
    campos = []
    pos = 0
    while len(campos) < 4:
        while datos[pos:pos + 1].isspace():
            pos += 1
        if datos[pos:pos + 1] == b"#":
            pos = datos.index(b"\n", pos) + 1
            continue
        inicio = pos
        while not datos[pos:pos + 1].isspace():
            pos += 1
        campos.append(datos[inicio:pos].decode())
    magico, ancho, alto, maximo = campos[0], int(campos[1]), int(campos[2]), int(campos[3])
    if magico != "P5" or maximo != 255:
        raise SystemExit(f"{ruta}: se esperaba un PGM P5 con máximo 255")
    return ancho, alto, list(datos[pos + 1:pos + 1 + ancho * alto])


def ecualizar(pixeles):
    n = len(pixeles)
    h = [0] * 256
    for p in pixeles:
        h[p] += 1
    c = []
    acumulado = 0
    for v in range(256):
        acumulado += h[v]
        c.append(acumulado)
    cmin = next(h[v] for v in range(256) if h[v])
    if n == cmin:
        return list(pixeles)
    den = n - cmin
    tabla = [max(0, min(255, (2 * (c[v] - cmin) * 255 + den) // (2 * den))) for v in range(256)]
    return [tabla[p] for p in pixeles]


def main():
    if len(sys.argv) != 3:
        raise SystemExit("uso: referencia_ecualizar.py <entrada.pgm> <salida.pgm>")
    ancho, alto, pixeles = leer_pgm(sys.argv[1])
    salida = bytes(ecualizar(pixeles))
    with open(sys.argv[2], "wb") as f:
        f.write(f"P5\n{ancho} {alto}\n255\n".encode() + salida)


if __name__ == "__main__":
    main()
