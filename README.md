# Steam en datos

![Demo del recomendador](demo-steam-en-datos.gif)

Todo el catálogo de Steam (157 mil registros) en Databricks: un tablero con estadísticas y un recomendador al que le pedís juegos con tus palabras.

> "juego cooperativo sin terror" → It Takes Two, Overcooked, Portal 2

## Cómo funciona

1. **bronze → silver → gold**: carga el CSV crudo, lo limpia y lo deja listo para usar.
2. **Tablero**: lanzamientos por año, géneros, precios, uso de IA y joyas ocultas.
3. **Recomendador (RAG)**: busca por significado entre los 5.000 juegos más populares, un LLM elige y el código controla que no invente.
4. **App**: una pantalla en Streamlit para probarlo.

## Falta

- Publicar la app
- Que cumpla mejor los pedidos con dos condiciones
- Recolectar reseñas y jugadores nuevos con AWS

Datos: [Steam Games Dataset](https://www.kaggle.com/datasets/fronkongames/steam-games-dataset), de Fronkon Games (MIT).
