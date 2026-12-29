# Steam en datos

Todo el catálogo de Steam (157 mil registros) en Databricks: un tablero con estadísticas y un recomendador al que le pedís juegos con tus palabras.

> "juego cooperativo sin terror" → It Takes Two, Overcooked, Portal 2

## Cómo funciona

1. **bronze → silver → gold**: carga el CSV crudo, lo limpia y lo deja listo para usar.
2. **Tablero**: lanzamientos por año, géneros, precios, uso de IA y joyas ocultas.
3. **Recomendador (RAG)**: busca por significado entre los 5.000 juegos más populares y un LLM elige y explica. SQL controla que no invente.

## Lo que encontré en el camino

- Silksong figuraba con 0 reseñas y tiene más de 340 mil. A casi todos los juegos de 2026 les faltaba ese dato, así que lo marqué como vacío en vez de 0.
- El LLM inventaba tags y no sabía decir "no hay nada". Probé tres versiones con los mismos 10 pedidos: la segunda corrigió eso pero empeoró la búsqueda, la tercera quedó mejor.

## Falta

- Que el filtro de "sin terror" no dependa del LLM
- Recolectar reseñas y jugadores nuevos con AWS
- Una pantalla para usarlo

## Para correrlo

Subí `games.csv` a un volume de Databricks y corré los archivos de `sql/` en orden. Después, los de `evaluacion/`.

Datos: [Steam Games Dataset](https://www.kaggle.com/datasets/fronkongames/steam-games-dataset), de Fronkon Games (MIT).
