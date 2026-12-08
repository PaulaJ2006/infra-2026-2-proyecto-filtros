# Informe

- [Arquitectura del servicio](./01-arquitectura.md)
- [El motor: filtros, paralelización y mediciones](./02-motor.md)
- [Despliegue](./03-despliegue.md)
- [Conclusiones](./04-conclusiones.md)

## Criterio de la rúbrica y archivo donde se atiende

| Criterio | Archivo |
|---|---|
| Corrección de los filtros nuevos | [02-motor.md](./02-motor.md): cómo se prueba cada filtro, con salida esperada calculada aparte |
| Paralelización con OpenMP | [02-motor.md](./02-motor.md): reparto por filas, reducciones con histogramas privados, `atomic` contra privados |
| Instrumentación y análisis | [02-motor.md](./02-motor.md#medición): método, speedup, eficiencia y Karp-Flatt; datos crudos en [`mediciones/`](../mediciones/) |
| Separación de componentes y despliegue local | [01-arquitectura.md](./01-arquitectura.md) y [03-despliegue.md](./03-despliegue.md), secciones 1 y 2 |
| Despliegue en la nube con Kubernetes | [03-despliegue.md](./03-despliegue.md), sección 3 |
| Automatización y calidad de código | [03-despliegue.md](./03-despliegue.md), secciones 4 y 5 |
| Informe y conclusiones | [04-conclusiones.md](./04-conclusiones.md) |
