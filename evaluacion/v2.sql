-- Databricks notebook source
-- MAGIC %md
-- MAGIC # Recomendador, versión 2
-- MAGIC Tags a evitar de una lista cerrada, evidencia copiada de la ficha y descarte de lo que no cumple

-- COMMAND ----------

-- 0. Guarda la versión 1 para que no se pise.
CREATE TABLE IF NOT EXISTS workspace.steam.eval_v1_resultados AS
SELECT * FROM workspace.steam.eval_resultados;

-- COMMAND ----------

-- 1. Reescribe el pedido y elige qué evitar, solo de los tags que existen.
CREATE OR REPLACE TABLE workspace.steam.eval_v2_reescritos AS
WITH vocabulario AS (
  SELECT array_join(sort_array(collect_set(trim(tag))), ', ') AS todos
  FROM workspace.steam.gold_juegos LATERAL VIEW explode(tags) v AS tag
)
SELECT p.id, p.texto,
  ai_query('databricks-llama-4-maverick', concat(
    'Rewrite this video game request as one short English description of the ideal game. ',
    'Keep EVERY quality the user asked for, with the same meaning: fast stays fast, short stays short, free stays free. Do not add qualities they did not ask for. ',
    'If the user does not want something, never mention it: describe the opposite instead. ',
    'Reply only with the description. Request: ', p.texto)) AS busqueda,
  ai_query('databricks-llama-4-maverick', concat(
    'Pick the tags for what the user explicitly does NOT want. Copy them exactly from this list of Steam tags: ', v.todos,
    '. Reply ONLY with tags from the list separated by commas, in English, no explanations. ',
    'If the user excludes nothing, reply NONE. Request: ', p.texto)) AS evitar_crudo
FROM workspace.steam.eval_pedidos p CROSS JOIN vocabulario v;

-- COMMAND ----------

-- 2. Deja solo tags reales.
CREATE OR REPLACE TABLE workspace.steam.eval_v2_evitar AS
WITH vocabulario AS (
  SELECT DISTINCT lower(trim(tag)) AS tag
  FROM workspace.steam.gold_juegos LATERAL VIEW explode(tags) v AS tag
),
partes AS (
  SELECT id, lower(trim(BOTH ' ."' FROM parte)) AS parte
  FROM workspace.steam.eval_v2_reescritos
  LATERAL VIEW explode(split(evitar_crudo, '[,;\n]')) p AS parte
)
SELECT r.id, collect_set(v.tag) AS evitar
FROM workspace.steam.eval_v2_reescritos r
LEFT JOIN partes p ON p.id = r.id
LEFT JOIN vocabulario v ON v.tag = p.parte
GROUP BY r.id;

-- COMMAND ----------

-- 3. Busca 30 candidatos y descarta los que tienen un tag a evitar.
CREATE OR REPLACE TABLE workspace.steam.eval_v2_candidatos AS
WITH encontrados AS (
  SELECT r.id, r.texto, s.app_id, s.nombre, s.pct_positivas, s.precio_usd, s.ficha
  FROM workspace.steam.eval_v2_reescritos r,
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
JOIN workspace.steam.eval_v2_evitar e ON e.id = c.id;

-- COMMAND ----------

-- 4. La IA evalúa y tiene que mostrar la prueba.
CREATE OR REPLACE TABLE workspace.steam.eval_v2_respuestas AS
WITH contexto AS (
  SELECT id, texto,
    array_join(collect_list(concat(left(ficha, 1500),
      '\nPrice USD: ', COALESCE(CAST(precio_usd AS STRING), 'unknown'),
      '\nPositive reviews: ', COALESCE(CAST(pct_positivas AS STRING), 'unknown')
    )), '\n---\n') AS fichas
  FROM workspace.steam.eval_v2_candidatos
  WHERE NOT descartado
  GROUP BY id, texto
)
SELECT id, texto, ai_query('databricks-llama-4-maverick', concat(
  'Sos un evaluador estricto de videojuegos. Usá SOLO los juegos de la lista y lo que dicen sus fichas. ',
  'Elegí los 5 más cercanos al pedido, del mejor al peor, y decidí con honestidad si cada uno lo cumple. ',
  'Reglas: "cumple" es true solo si la ficha respalda TODO lo que se pide; si falta algo o no se sabe, es false. ',
  'Parecerse en el tema no alcanza. Si se pide una cantidad de jugadores, la ficha tiene que permitirla. ',
  'No pongas dos juegos de la misma saga. En "motivo" no afirmes nada que la ficha no diga. ',
  'En "evidencia" copiá textual, en el idioma original, una frase corta o un tag de la ficha que lo demuestre. ',
  'Respondé SOLO un array JSON, sin texto antes ni después, con este formato: ',
  '[{"nombre": "nombre exacto de la ficha", "cumple": true, "motivo": "una frase en español rioplatense", "evidencia": "texto copiado"}]',
  '\n\nPEDIDO: ', texto, '\n\nJUEGOS:\n', fichas)) AS respuesta
FROM contexto;

-- COMMAND ----------

-- 5. Una fila por juego, con los controles.
CREATE OR REPLACE TABLE workspace.steam.eval_v2_resultados AS
WITH leidas AS (
  SELECT id, texto,
    from_json(regexp_extract(respuesta, '(?s)(\\[.*\\])', 1),
      'array<struct<nombre:string,cumple:boolean,motivo:string,evidencia:string>>') AS lista
  FROM workspace.steam.eval_v2_respuestas
),
filas AS (
  SELECT id, texto, lista IS NULL AS formato_roto, pos + 1 AS puesto,
    r.nombre, r.cumple, r.motivo, r.evidencia
  FROM leidas LATERAL VIEW OUTER posexplode(lista) x AS pos, r
),
controladas AS (
  SELECT f.*,
    COALESCE(c.app_id IS NOT NULL, false) AS estaba_en_la_lista,
    COALESCE(length(trim(f.evidencia)) > 2 AND contains(
      regexp_replace(lower(c.ficha), '\\s+', ' '),
      regexp_replace(lower(trim(BOTH ' ."' FROM f.evidencia)), '\\s+', ' ')), false) AS evidencia_real
  FROM filas f
  LEFT JOIN (SELECT * FROM workspace.steam.eval_v2_candidatos WHERE NOT descartado) c
    ON c.id = f.id AND lower(trim(c.nombre)) = lower(trim(f.nombre))
)
SELECT *, COALESCE(cumple, false) AND estaba_en_la_lista AND evidencia_real AS se_recomienda
FROM controladas;

-- COMMAND ----------

-- 6. RESULTADO A: qué entendió y cuántos quedaron.
SELECT r.id, r.texto, r.busqueda, e.evitar,
  COUNT_IF(NOT c.descartado) AS quedaron
FROM workspace.steam.eval_v2_reescritos r
JOIN workspace.steam.eval_v2_evitar e ON e.id = r.id
JOIN workspace.steam.eval_v2_candidatos c ON c.id = r.id
GROUP BY r.id, r.texto, r.busqueda, e.evitar
ORDER BY r.id;

-- COMMAND ----------

-- 7. RESULTADO B: juego por juego. Solo se recomiendan los que tienen se_recomienda = true.
SELECT id, texto, puesto, nombre, se_recomienda, cumple, evidencia_real, evidencia, motivo
FROM workspace.steam.eval_v2_resultados
ORDER BY id, puesto;

-- COMMAND ----------

-- 8. RESULTADO C: cuántas recomendaciones quedan por pedido.
SELECT id, texto,
  COUNT(nombre) AS evaluados,
  COUNT_IF(se_recomienda) AS recomendados,
  COUNT_IF(cumple AND NOT evidencia_real) AS frenados_por_evidencia_falsa,
  MAX(formato_roto) AS formato_roto
FROM workspace.steam.eval_v2_resultados
GROUP BY id, texto
ORDER BY id;
