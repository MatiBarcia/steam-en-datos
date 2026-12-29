-- Databricks notebook source
-- MAGIC %md
-- MAGIC # Recomendador, versión 3
-- MAGIC SQL separa lo que se quiere de lo que no antes de llamar al LLM

-- COMMAND ----------

-- 1. Separa el pedido, traduce lo que se quiere y elige tags solo para lo que no se quiere.
CREATE OR REPLACE TABLE workspace.steam.eval_v3_reescritos AS
WITH vocabulario AS (
  SELECT array_join(sort_array(collect_set(trim(tag))), ', ') AS todos
  FROM workspace.steam.gold_juegos LATERAL VIEW explode(tags) v AS tag
),
partido AS (
  SELECT id, texto,
    trim(regexp_replace(texto, '(?i),?\\s*\\b(sin|nada de|no quiero)\\b[^,.]*', '')) AS quiere,
    trim(regexp_extract(texto, '(?i)\\b(sin|nada de|no quiero)\\b([^,.]*)', 2)) AS no_quiere
  FROM workspace.steam.eval_pedidos
)
SELECT p.id, p.texto, p.quiere, p.no_quiere,
  ai_query('databricks-llama-4-maverick', concat(
    'Translate this video game request into one short English sentence describing the game. ',
    'Keep the exact meaning and do not add anything that is not in the request. ',
    'Reply only with the sentence. Request: ', p.quiere)) AS busqueda,
  CASE WHEN p.no_quiere = '' THEN 'NONE' ELSE
    ai_query('databricks-llama-4-maverick', concat(
      'A player does NOT want this in a video game: "', p.no_quiere, '" (in Spanish). ',
      'Copy from the list below the 1 to 3 Steam tags that mean exactly that. ',
      'Reply ONLY with the tags separated by commas, or NONE if no tag means that. List: ', v.todos))
  END AS evitar_crudo
FROM partido p CROSS JOIN vocabulario v;

-- COMMAND ----------

-- 2. Deja solo tags reales.
CREATE OR REPLACE TABLE workspace.steam.eval_v3_evitar AS
WITH vocabulario AS (
  SELECT DISTINCT lower(trim(tag)) AS tag
  FROM workspace.steam.gold_juegos LATERAL VIEW explode(tags) v AS tag
),
partes AS (
  SELECT id, lower(trim(BOTH ' ."' FROM parte)) AS parte
  FROM workspace.steam.eval_v3_reescritos
  LATERAL VIEW posexplode(split(evitar_crudo, '[,;\n]')) p AS pos, parte
  WHERE pos < 3
)
SELECT r.id, collect_set(v.tag) AS evitar
FROM workspace.steam.eval_v3_reescritos r
LEFT JOIN partes p ON p.id = r.id
LEFT JOIN vocabulario v ON v.tag = p.parte
GROUP BY r.id;

-- COMMAND ----------

-- 3. Busca 30 candidatos y descarta los que tienen un tag a evitar.
CREATE OR REPLACE TABLE workspace.steam.eval_v3_candidatos AS
WITH encontrados AS (
  SELECT r.id, r.texto, s.app_id, s.nombre, s.pct_positivas, s.precio_usd, s.ficha
  FROM workspace.steam.eval_v3_reescritos r,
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
JOIN workspace.steam.eval_v3_evitar e ON e.id = c.id;

-- COMMAND ----------

-- 4. La IA evalúa y tiene que mostrar la prueba.
CREATE OR REPLACE TABLE workspace.steam.eval_v3_respuestas AS
WITH contexto AS (
  SELECT id, texto,
    array_join(collect_list(concat(left(ficha, 1500),
      '\nPrice USD: ', COALESCE(CAST(precio_usd AS STRING), 'unknown'),
      '\nPositive reviews: ', COALESCE(CAST(pct_positivas AS STRING), 'unknown')
    )), '\n---\n') AS fichas
  FROM workspace.steam.eval_v3_candidatos
  WHERE NOT descartado
  GROUP BY id, texto
)
SELECT id, texto, ai_query('databricks-llama-4-maverick', concat(
  'Sos un evaluador estricto de videojuegos. Usá SOLO los juegos de la lista y lo que dicen sus fichas. ',
  'Elegí los 5 más cercanos al pedido, del mejor al peor, y decidí con honestidad si cada uno lo cumple. ',
  'Reglas: "cumple" es true solo si la ficha respalda todos los requisitos concretos (género, tema, duración, precio, jugadores); si falta alguno, es false. ',
  'Las situaciones de uso, como charlar con amigos o jugar después del trabajo, no necesitan prueba. ',
  'Parecerse en el tema no alcanza. Si se pide una cantidad de jugadores, la ficha tiene que permitirla. ',
  'No pongas dos juegos de la misma saga. En "motivo" no afirmes nada que la ficha no diga. ',
  'En "evidencia" copiá textual, en el idioma original, una frase completa o tags de la ficha separados por comas, que demuestren justo lo que se pidió. ',
  'Respondé SOLO un array JSON, sin texto antes ni después, con este formato: ',
  '[{"nombre": "nombre exacto de la ficha", "cumple": true, "motivo": "una frase en español rioplatense", "evidencia": "texto copiado"}]',
  '\n\nPEDIDO: ', texto, '\n\nJUEGOS:\n', fichas)) AS respuesta
FROM contexto;

-- COMMAND ----------

-- 5. Una fila por juego, con los controles.
CREATE OR REPLACE TABLE workspace.steam.eval_v3_resultados AS
WITH leidas AS (
  SELECT id, texto,
    from_json(regexp_extract(respuesta, '(?s)(\\[.*\\])', 1),
      'array<struct<nombre:string,cumple:boolean,motivo:string,evidencia:string>>') AS lista
  FROM workspace.steam.eval_v3_respuestas
),
filas AS (
  SELECT id, texto, lista IS NULL AS formato_roto, pos + 1 AS puesto,
    r.nombre, r.cumple, r.motivo, r.evidencia
  FROM leidas LATERAL VIEW OUTER posexplode(lista) x AS pos, r
),
controladas AS (
  SELECT f.*,
    COALESCE(c.app_id IS NOT NULL, false) AS estaba_en_la_lista,
    COALESCE(length(trim(f.evidencia)) > 2 AND forall(split(f.evidencia, ','), e -> contains(
      regexp_replace(lower(c.ficha), '\\s+', ' '),
      regexp_replace(lower(trim(BOTH ' ."' FROM e)), '\\s+', ' '))), false) AS evidencia_real
  FROM filas f
  LEFT JOIN (SELECT * FROM workspace.steam.eval_v3_candidatos WHERE NOT descartado) c
    ON c.id = f.id AND lower(trim(c.nombre)) = lower(trim(f.nombre))
)
SELECT *, COALESCE(cumple, false) AND estaba_en_la_lista AND evidencia_real AS se_recomienda
FROM controladas;

-- COMMAND ----------

-- 6. RESULTADO A: qué entendió y cuántos quedaron.
SELECT r.id, r.quiere, r.no_quiere, r.busqueda, r.evitar_crudo, e.evitar,
  COUNT_IF(NOT c.descartado) AS quedaron
FROM workspace.steam.eval_v3_reescritos r
JOIN workspace.steam.eval_v3_evitar e ON e.id = r.id
JOIN workspace.steam.eval_v3_candidatos c ON c.id = r.id
GROUP BY r.id, r.quiere, r.no_quiere, r.busqueda, r.evitar_crudo, e.evitar
ORDER BY r.id;

-- COMMAND ----------

-- 7. RESULTADO B: juego por juego. Solo se recomiendan los que tienen se_recomienda = true.
SELECT id, texto, puesto, nombre, se_recomienda, cumple, evidencia_real, evidencia, motivo
FROM workspace.steam.eval_v3_resultados
ORDER BY id, puesto;

-- COMMAND ----------

-- 8. RESULTADO C: cuántas recomendaciones quedan por pedido.
SELECT id, texto,
  COUNT(nombre) AS evaluados,
  COUNT_IF(se_recomienda) AS recomendados,
  COUNT_IF(cumple AND NOT evidencia_real) AS frenados_por_evidencia_falsa,
  MAX(formato_roto) AS formato_roto
FROM workspace.steam.eval_v3_resultados
GROUP BY id, texto
ORDER BY id;
