"""Calcula aparte el gaussiano esperado, sin compartir código con el motor.

    python3 tests/referencia_gaussiano.py tests/datos/gris.pgm tests/datos/gaussiano.pgm

Aquí todo es entero y exacto: la máscara de 5x5 es el producto de [1 4 6 4 1]
consigo misma, con suma 256. El redondeo al más cercano con los empates hacia
arriba de num/256 es (2*num + 256) // 512. El motor lo calcula en double y en
dos pasadas; que coincidan byte a byte dice que las dos lecturas de la
definición dan lo mismo.
"""

import sys

K = [1, 4, 6, 4, 1]


def leer_pgm(ruta):
    with open(ruta, "rb") as f:
        datos = f.read()
    campos, pos = [], 0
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


def gaussiano(ancho, alto, px):
    def pixel(x, y):
        x = min(max(x, 0), ancho - 1)
        y = min(max(y, 0), alto - 1)
        return px[y * ancho + x]

    salida = []
    for y in range(alto):
        for x in range(ancho):
            num = sum(K[j + 2] * K[i + 2] * pixel(x + i, y + j)
                      for j in range(-2, 3) for i in range(-2, 3))
            salida.append(min(255, (2 * num + 256) // 512))
    return salida


def main():
    if len(sys.argv) != 3:
        raise SystemExit("uso: referencia_gaussiano.py <entrada.pgm> <salida.pgm>")
    ancho, alto, px = leer_pgm(sys.argv[1])
    with open(sys.argv[2], "wb") as f:
        f.write(f"P5\n{ancho} {alto}\n255\n".encode() + bytes(gaussiano(ancho, alto, px)))


if __name__ == "__main__":
    main()