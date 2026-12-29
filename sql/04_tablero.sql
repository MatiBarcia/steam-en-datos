-- Databricks notebook source
-- Juegos por año y uso de IA

SELECT anio, COUNT(*) AS juegos,
  ROUND(100.0 * COUNT_IF(usa_ia) / COUNT(*), 1) AS pct_declara_ia
FROM workspace.steam.gold_juegos
WHERE anio BETWEEN 2010 AND 2026
GROUP BY anio ORDER BY anio;

-- COMMAND ----------

-- Qué géneros crecen (un juego puede tener varios)
WITH total AS (
  SELECT anio, COUNT(*) AS juegos_anio
  FROM workspace.steam.gold_juegos
  WHERE anio BETWEEN 2015 AND 2026 AND generos IS NOT NULL
  GROUP BY anio
),
por_genero AS (
  SELECT anio, genero, COUNT(*) AS juegos
  FROM workspace.steam.gold_juegos
  LATERAL VIEW explode(generos) g AS genero
  WHERE anio BETWEEN 2015 AND 2026
  GROUP BY anio, genero
)
SELECT p.anio, p.genero, p.juegos,
  ROUND(100.0 * p.juegos / t.juegos_anio, 1) AS pct_del_anio
FROM por_genero p JOIN total t ON t.anio = p.anio
WHERE p.genero IN ('Action','Adventure','Casual','RPG','Simulation','Strategy')
ORDER BY p.genero, p.anio;

-- COMMAND ----------

-- Reseñas según el precio. Si falta el de lista usa el actual, que puede tener descuento
WITH precios AS (
  SELECT pct_positivas,
    COALESCE(precio_lista_usd, precio_usd) AS precio
  FROM workspace.steam.gold_juegos
  WHERE resenas_total >= 50
)
SELECT
  CASE WHEN precio IS NULL THEN '7. Sin dato'
       WHEN precio = 0 THEN '1. Gratis'
       WHEN precio < 5 THEN '2. Menos de 5'
       WHEN precio < 15 THEN '3. De 5 a 15'
       WHEN precio < 30 THEN '4. De 15 a 30'
       WHEN precio < 60 THEN '5. De 30 a 60'
       ELSE '6. 60 o más' END AS rango_precio,
  COUNT(*) AS juegos,
  ROUND(percentile_approx(pct_positivas, 0.5), 1) AS pct_positivas_mediana
FROM precios
GROUP BY 1 ORDER BY 1;

-- COMMAND ----------

-- Joyas ocultas
SELECT nombre, anio, COALESCE(precio_lista_usd, precio_usd) AS precio_usd,
  resenas_total, pct_positivas
FROM workspace.steam.gold_juegos
WHERE resenas_total BETWEEN 200 AND 2000 AND pct_positivas >= 97
ORDER BY pct_positivas DESC, resenas_total DESC
LIMIT 50;
