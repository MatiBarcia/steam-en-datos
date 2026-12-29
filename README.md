# Steam en datos

Todo el catálogo de Steam (157 mil registros) en Databricks: un tablero con estadísticas y un recomendador al que le pedís juegos con tus palabras.

> "juego cooperativo sin terror" → It Takes Two, Overcooked, Portal 2

## Cómo funciona

1. **bronze → silver → gold**: carga el CSV crudo, lo limpia y lo deja listo para usar.
2. **Tablero**: lanzamientos por año, géneros, precios, uso de IA y joyas ocultas.
3. **Recomendador (RAG)**: busca por significado entre los 5.000 juegos más populares y un LLM elige y explica. SQL controla que no invente.

## Falta

- Que el filtro de "sin terror" no dependa del LLM
- Recolectar reseñas y jugadores nuevos con AWS
- Una pantalla para usarlo

Datos: [Steam Games Dataset](https://www.kaggle.com/datasets/fronkongames/steam-games-dataset), de Fronkon Games (MIT).
