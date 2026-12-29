-- Databricks notebook source
-- MAGIC %md
-- MAGIC # Recomendador, versión 1

-- COMMAND ----------

-- 1. Los pedidos.
CREATE OR REPLACE TABLE workspace.steam.eval_pedidos AS
SELECT * FROM VALUES
  (1, 'mundo abierto ágil, para jugar mientras hablo con amigos, sin prestar atención a la historia'),
  (2, 'juego cooperativo sin terror'),
  (3, 'juego para pasar miedo'),
  (4, 'limpiar oleadas enormes de enemigos con poderes mágicos'),
  (5, 'un juego corto para terminar en una tarde'),
  (6, 'algo tranquilo para relajarme después del trabajo, sin violencia'),
  (7, 'manejar un equipo o una empresa mirando muchas estadísticas'),
  (8, 'combate con espada y jefes muy difíciles'),
  (9, 'un juego gratis para jugar con tres amigos'),
  (10, 'un simulador de presentar impuestos en Marte')
AS t(id, texto);

-- COMMAND ----------

-- 2. La IA reescribe cada pedido y anota qué hay que evitar.
CREATE OR REPLACE TABLE workspace.steam.eval_reescritos AS
SELECT id, texto,
  ai_query('databricks-llama-4-maverick', concat(
    'Rewrite this video game request as one short English description of the ideal game: genre, mood, pace and features. ',
    'If the user does not want something, never mention it: describe the opposite instead. ',
    'Reply only with the description. Request: ', texto)) AS busqueda,
  ai_query('databricks-llama-4-maverick', concat(
    'Which Steam tags does this user explicitly NOT want? Reply ONLY with tags separated by commas, no explanations. ',
    'If nothing is excluded reply NONE. ',
    'Example: "shooter sin zombies" -> Zombies. Example: "juego de autos" -> NONE. Request: ', texto)) AS evitar_crudo
FROM workspace.steam.eval_pedidos;

-- COMMAND ----------

-- 3. De lo que hay que evitar, quedan solo los tags que existen de verdad en Steam.
CREATE OR REPLACE TABLE workspace.steam.eval_evitar AS
WITH vocabulario AS (
  SELECT DISTINCT lower(trim(tag)) AS tag
  FROM workspace.steam.gold_juegos LATERAL VIEW explode(tags) v AS tag
),
partes AS (
  SELECT id, lower(trim(BOTH ' ."' FROM parte)) AS parte
  FROM workspace.steam.eval_reescritos
  LATERAL VIEW explode(split(evitar_crudo, '[,;\n]')) p AS parte
)
SELECT r.id, collect_set(v.tag) AS evitar
FROM workspace.steam.eval_reescritos r
LEFT JOIN partes p ON p.id = r.id
LEFT JOIN vocabulario v ON v.tag = p.parte
GROUP BY r.id;

-- COMMAND ----------

-- 4. Busca 30 candidatos por pedido y descarta los que tienen un tag a evitar.
CREATE OR REPLACE TABLE workspace.steam.eval_candidatos AS
WITH encontrados AS (
  SELECT r.id, r.texto, s.app_id, s.nombre, s.pct_positivas, s.precio_usd, s.ficha
  FROM workspace.steam.eval_reescritos r,
  LATERAL (
    SELECT * FROM vector_search(
      index => 'workspace.steam.fichas_index',
      query_text => r.busqueda,
      num_results => 30)
  ) s
)
SELECT c.*,
  COALESCE(exists(g.tags, t -> exists(e.evitar, x -> contains(lower(t), x))), false) AS descartado
FROM encontrados c
JOIN workspace.steam.gold_juegos g ON g.app_id = c.app_id
JOIN workspace.steam.eval_evitar e ON e.id = c.id;

-- COMMAND ----------

-- 5. La IA elige hasta 5 y responde en un formato fijo (JSON) que se puede revisar con SQL.
CREATE OR REPLACE TABLE workspace.steam.eval_respuestas AS
WITH contexto AS (
  SELECT id, texto,
    array_join(collect_list(concat(left(ficha, 1000),
      '\nPrice USD: ', COALESCE(CAST(precio_usd AS STRING), 'unknown'),
      '\nPositive reviews: ', COALESCE(CAST(pct_positivas AS STRING), 'unknown')
    )), '\n---\n') AS fichas
  FROM workspace.steam.eval_candidatos
  WHERE NOT descartado
  GROUP BY id, texto
)
SELECT id, texto, ai_query('databricks-llama-4-maverick', concat(
  'Sos un recomendador de videojuegos. Usá SOLO los juegos de la lista. ',
  'Elegí hasta 5 que cumplan TODO el pedido, del mejor al peor. Si sirven menos, poné menos. ',
  'Si ninguno cumple de verdad, respondé []. ',
  'Respondé SOLO un array JSON, sin texto antes ni después, con este formato: ',
  '[{"nombre": "nombre exacto de la ficha", "motivo": "una frase en español rioplatense", "tags": ["2 a 4 tags copiados de la línea Tags o Genres"]}]',
  '\n\nPEDIDO: ', texto, '\n\nJUEGOS:\n', fichas)) AS respuesta
FROM contexto;

-- COMMAND ----------

-- 6. Una fila por recomendación, con dos controles automáticos.
CREATE OR REPLACE TABLE workspace.steam.eval_resultados AS
WITH leidas AS (
  SELECT id, texto, respuesta,
    from_json(regexp_extract(respuesta, '(?s)(\\[.*\\])', 1),
      'array<struct<nombre:string,motivo:string,tags:array<string>>>') AS lista
  FROM workspace.steam.eval_respuestas
),
filas AS (
  SELECT id, texto, lista IS NULL AS formato_roto, pos + 1 AS puesto, r.nombre, r.motivo, r.tags
  FROM leidas LATERAL VIEW OUTER posexplode(lista) x AS pos, r
)
SELECT f.id, f.texto, f.puesto, f.nombre, f.motivo, f.tags AS tags_citados, f.formato_roto,
  CASE WHEN f.nombre IS NOT NULL THEN c.app_id IS NOT NULL END AS estaba_en_la_lista,
  CASE WHEN f.nombre IS NOT NULL THEN
    COALESCE(forall(f.tags, t -> contains(lower(c.ficha), lower(trim(t)))), false) END AS tags_reales
FROM filas f
LEFT JOIN (SELECT * FROM workspace.steam.eval_candidatos WHERE NOT descartado) c
  ON c.id = f.id AND lower(trim(c.nombre)) = lower(trim(f.nombre));

-- COMMAND ----------

-- 7. RESULTADO A: qué entendió la IA en cada pedido y cuántos candidatos quedaron.
SELECT r.id, r.texto, r.busqueda, e.evitar,
  COUNT_IF(NOT c.descartado) AS quedaron
FROM workspace.steam.eval_reescritos r
JOIN workspace.steam.eval_evitar e ON e.id = r.id
JOIN workspace.steam.eval_candidatos c ON c.id = r.id
GROUP BY r.id, r.texto, r.busqueda, e.evitar
ORDER BY r.id;

-- COMMAND ----------

-- 8. RESULTADO B: las recomendaciones.
SELECT id, texto, puesto, nombre, motivo, tags_citados, estaba_en_la_lista, tags_reales, formato_roto
FROM workspace.steam.eval_resultados
ORDER BY id, puesto;

-- COMMAND ----------

-- 9. RESULTADO C: el resumen automático.
SELECT
  COUNT(nombre) AS recomendaciones,
  COUNT_IF(estaba_en_la_lista) AS juegos_reales,
  COUNT_IF(tags_reales) AS con_tags_reales,
  COUNT(DISTINCT CASE WHEN nombre IS NULL AND NOT formato_roto THEN id END) AS pedidos_sin_recomendacion,
  COUNT(DISTINCT CASE WHEN formato_roto THEN id END) AS pedidos_con_formato_roto
FROM workspace.steam.eval_resultados;
