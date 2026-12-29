-- Databricks notebook source
-- Tipos correctos, listas separadas y una fila por juego

CREATE OR REPLACE TABLE workspace.steam.silver_games AS
SELECT
  AppID AS app_id,
  Name AS nombre,
  CAST(COALESCE(
    try_to_timestamp(`Release date`, 'MMM d, yyyy'),
    try_to_timestamp(`Release date`, 'MMM yyyy')
  ) AS DATE) AS fecha_salida,
  Price AS precio_usd,
  `Initial price` AS precio_lista_usd,
  `Discount percent` AS descuento_pct,
  try_cast(split_part(`Estimated owners`, ' - ', 1) AS BIGINT) AS duenos_min,
  try_cast(split_part(`Estimated owners`, ' - ', 2) AS BIGINT) AS duenos_max,
  `Peak CCU` AS pico_jugadores,
  Positive AS resenas_pos,
  Negative AS resenas_neg,
  COALESCE(Recommendations, 0) AS recomendaciones,
  Positive + Negative AS resenas_total,
  ROUND(100.0 * Positive / NULLIF(Positive + Negative, 0), 1) AS pct_positivas,
  NULLIF(`Metacritic score`, 0) AS metacritic,
  split(Genres, ',') AS generos,
  split(Tags, ',') AS tags,
  split(Categories, ',') AS categorias,
  regexp_extract_all(`Supported languages`, "'([^']+)'", 1) AS idiomas,
  Developers AS desarrollador,
  Publishers AS editor,
  `About the game` AS descripcion,
  `Uses AI` AS usa_ia,
  lower(Name) LIKE '%playtest' AS es_playtest,
  `Last updated` AS actualizado
FROM workspace.steam.bronze_games
QUALIFY ROW_NUMBER() OVER (PARTITION BY AppID ORDER BY `Last updated` DESC) = 1;
