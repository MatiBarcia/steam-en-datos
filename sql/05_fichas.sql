-- Databricks notebook source
-- Una ficha de texto por juego para el buscador
-- Después crear el índice workspace.steam.fichas_index desde Catalog:
--   primary key app_id, embeddings sobre ficha, modelo databricks-qwen3-embedding-0-6b, sync Triggered

CREATE OR REPLACE TABLE workspace.steam.gold_fichas
TBLPROPERTIES (delta.enableChangeDataFeed = true)
AS SELECT
  app_id, nombre, anio,
  CAST(COALESCE(precio_lista_usd, precio_usd) AS DOUBLE) AS precio_usd,
  CAST(pct_positivas AS DOUBLE) AS pct_positivas,
  popularidad,
  concat_ws('\n',
    concat('Name: ', nombre),
    concat('Genres: ', array_join(generos, ', ')),
    concat('Tags: ', array_join(tags, ', ')),
    concat('Features: ', array_join(categorias, ', ')),
    concat('Description: ', left(descripcion, 2000))
  ) AS ficha
FROM workspace.steam.gold_juegos
WHERE descripcion IS NOT NULL AND popularidad IS NOT NULL
ORDER BY popularidad DESC
LIMIT 5000;
