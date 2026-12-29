-- Databricks notebook source
-- Saca playtests y ediciones repetidas. Donde faltan las reseñas pone NULL, no 0

CREATE OR REPLACE TABLE workspace.steam.gold_juegos AS
WITH base AS (
  SELECT
    *,
    resenas_total = 0 AND (tags IS NULL OR recomendaciones > 0) AS faltan_resenas,
    ROW_NUMBER() OVER (
      PARTITION BY lower(nombre), desarrollador, fecha_salida
      ORDER BY recomendaciones DESC, app_id
    ) AS nro_version
  FROM workspace.steam.silver_games
  WHERE NOT es_playtest
)
SELECT
  app_id, nombre, fecha_salida, YEAR(fecha_salida) AS anio,
  precio_usd, precio_lista_usd, descuento_pct,
  CASE WHEN NOT faltan_resenas THEN resenas_total END AS resenas_total,
  pct_positivas,
  CASE WHEN recomendaciones > 0 OR NOT faltan_resenas
       THEN GREATEST(resenas_total, recomendaciones) END AS popularidad,
  faltan_resenas,
  metacritic, generos, tags, categorias, idiomas,
  desarrollador, editor, descripcion, usa_ia
FROM base
WHERE nro_version = 1;
