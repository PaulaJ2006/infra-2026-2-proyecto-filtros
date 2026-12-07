"""Calcula aparte la salida esperada de Sobel, sin compartir código con el motor.

Se usó para escribir tests/datos/sobel.pgm a partir de tests/datos/gris.pgm:

    python3 tests/referencia_sobel.py tests/datos/gris.pgm tests/datos/sobel.pgm

Aplica las dos máscaras como convoluciones explícitas de 3x3, cada una en su
propio recorrido, con los bordes por repetición del píxel más cercano y el
redondeo al final con empates hacia arriba. Si el motor y este programa
coinciden byte a byte, las dos lecturas de la definición dicen lo mismo.
"""

import math
import sys

GX = [[-1, 0, 1], [-2, 0, 2], [-1, 0, 1]]
GY = [[-1, -2, -1], [0, 0, 0], [1, 2, 1]]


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
    pixeles = datos[pos + 1:pos + 1 + ancho * alto]
    return ancho, alto, [list(pixeles[y * ancho:(y + 1) * ancho]) for y in range(alto)]


def convolucion(img, ancho, alto, mascara):
    salida = [[0.0] * ancho for _ in range(alto)]
    for y in range(alto):
        for x in range(ancho):
            suma = 0.0
            for j in range(-1, 2):
                for i in range(-1, 2):
                    yy = min(max(y + j, 0), alto - 1)
                    xx = min(max(x + i, 0), ancho - 1)
                    suma += mascara[j + 1][i + 1] * img[yy][xx]
            salida[y][x] = suma
    return salida


def redondear(v):
    return max(0, min(255, math.floor(v + 0.5)))


def main():
    if len(sys.argv) != 3:
        raise SystemExit("uso: referencia_sobel.py <entrada.pgm> <salida.pgm>")
    ancho, alto, img = leer_pgm(sys.argv[1])
    gx = convolucion(img, ancho, alto, GX)
    gy = convolucion(img, ancho, alto, GY)
    salida = bytes(
        redondear(math.sqrt(gx[y][x] ** 2 + gy[y][x] ** 2))
        for y in range(alto)
        for x in range(ancho)
    )
    with open(sys.argv[2], "wb") as f:
        f.write(f"P5\n{ancho} {alto}\n255\n".encode() + salida)


if __name__ == "__main__":
    main()
