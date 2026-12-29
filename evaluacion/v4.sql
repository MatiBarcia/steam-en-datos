-- Databricks notebook source
-- MAGIC %md
-- MAGIC # Recomendador, versión 4
-- MAGIC Los tags a evitar salen de una tabla fija, no del LLM. Además saca los Friend's Pass y las sagas repetidas

-- COMMAND ----------

-- 1. Qué tags de Steam evitar según la palabra que viene después de "sin"
CREATE OR REPLACE TABLE workspace.steam.reglas_evitar AS
SELECT * FROM VALUES
  ('terror', 'horror'), ('miedo', 'horror'), ('susto', 'horror'),
  ('violen', 'violent'), ('violen', 'gore'), ('sangre', 'gore'), ('sangre', 'blood'),
  ('historia', 'story rich'), ('zombi', 'zombies'), ('anime', 'anime'),
  ('multijugador', 'multiplayer'), ('online', 'online co-op'), ('online', 'online pvp'),
  ('pvp', 'pvp'), ('tiros', 'shooter'), ('disparos', 'shooter'),
  ('dificil', 'difficult'), ('difícil', 'difficult'), ('turnos', 'turn-based'),
  ('puzzle', 'puzzle'), ('acertijos', 'puzzle'), ('pixel', 'pixel graphics'),
  ('sexual', 'sexual content'), ('sexual', 'nudity'), ('primera persona', 'first-person')
AS t(palabra, tag);

-- COMMAND ----------

-- 2. Separa lo que se quiere de lo que no, y traduce solo la primera parte
CREATE OR REPLACE TABLE workspace.steam.eval_v4_pedidos AS
WITH partido AS (
  SELECT id, texto,
    trim(regexp_replace(texto, '(?i),?\\s*\\b(sin|nada de|no quiero)\\b[^,.]*', '')) AS quiere,
    lower(trim(regexp_extract(texto, '(?i)\\b(sin|nada de|no quiero)\\b([^,.]*)', 2))) AS no_quiere
  FROM workspace.steam.eval_pedidos
),
con_reglas AS (
  SELECT p.id, p.texto, p.quiere, p.no_quiere, collect_set(r.tag) AS evitar
  FROM partido p
  LEFT JOIN workspace.steam.reglas_evitar r ON contains(p.no_quiere, r.palabra)
  GROUP BY p.id, p.texto, p.quiere, p.no_quiere
)
SELECT *,
  no_quiere <> '' AND size(evitar) = 0 AS falta_regla,
  ai_query('databricks-llama-4-maverick', concat(
    'Translate this video game request into one short English sentence describing the game. ',
    'Keep the exact meaning and do not add anything that is not in the request. ',
    'Reply only with the sentence. Request: ', quiere)) AS busqueda
FROM con_reglas;

-- COMMAND ----------

-- 3. Trae 50 juegos, filtra y se queda con los 30 más parecidos
CREATE OR REPLACE TABLE workspace.steam.eval_v4_candidatos AS
WITH encontrados AS (
  SELECT p.id, p.texto, p.evitar, s.app_id, s.nombre, s.pct_positivas, s.precio_usd, s.ficha, s.search_score
  FROM workspace.steam.eval_v4_pedidos p,
  LATERAL (
    SELECT * FROM vector_search(
      index => 'workspace.steam.fichas_index',
      query_text => p.busqueda,
      num_results => 50)
  ) s
),
filtrados AS (
  SELECT e.*,
    ROW_NUMBER() OVER (PARTITION BY e.id ORDER BY e.search_score DESC) AS orden
  FROM encontrados e
  JOIN workspace.steam.gold_juegos g ON g.app_id = e.app_id
  WHERE NOT COALESCE(exists(g.tags, t -> exists(e.evitar, x -> contains(lower(t), x))), false)
    AND NOT lower(e.nombre) RLIKE 'friend.{0,2} pass'
)
SELECT * FROM filtrados WHERE orden <= 30;

-- COMMAND ----------

-- 4. El LLM evalúa los candidatos
CREATE OR REPLACE TABLE workspace.steam.eval_v4_respuestas AS
WITH contexto AS (
  SELECT id, texto,
    array_join(collect_list(concat(left(ficha, 1500),
      '\nPrice USD: ', COALESCE(CAST(precio_usd AS STRING), 'unknown'),
      '\nPositive reviews: ', COALESCE(CAST(pct_positivas AS STRING), 'unknown')
    )), '\n---\n') AS fichas
  FROM workspace.steam.eval_v4_candidatos
  GROUP BY id, texto
)
SELECT id, texto, ai_query('databricks-llama-4-maverick', concat(
  'Sos un evaluador estricto de videojuegos. Usá SOLO los juegos de la lista y lo que dicen sus fichas. ',
  'Elegí los 8 más cercanos al pedido, del mejor al peor, de sagas distintas, y decidí con honestidad si cada uno lo cumple. ',
  'Reglas: "cumple" es true solo si la ficha respalda todos los requisitos concretos (género, tema, duración, precio, jugadores); si falta alguno, es false. ',
  'Parecerse en el tema no alcanza. Las situaciones de uso, como charlar con amigos o jugar después del trabajo, no necesitan prueba. ',
  'Si se pide una cantidad de jugadores, sirven los juegos que permiten esa cantidad o más. ',
  'En "motivo" no afirmes nada que la ficha no diga. ',
  'En "evidencia" copiá textual, en el idioma original, una frase corta o tags de la ficha que demuestren lo que se pidió. ',
  'Respondé SOLO un array JSON, sin texto antes ni después, con este formato: ',
  '[{"nombre": "nombre exacto de la ficha", "cumple": true, "motivo": "una frase en español rioplatense", "evidencia": "texto copiado"}]',
  '\n\nPEDIDO: ', texto, '\n\nJUEGOS:\n', fichas)) AS respuesta
FROM contexto;

-- COMMAND ----------

-- 5. Controles: el juego existe, parte de la evidencia es real, uno por saga y 5 como máximo
CREATE OR REPLACE TABLE workspace.steam.eval_v4_resultados AS
WITH leidas AS (
  SELECT id, texto,
    from_json(regexp_extract(respuesta, '(?s)(\\[.*\\])', 1),
      'array<struct<nombre:string,cumple:boolean,motivo:string,evidencia:string>>') AS lista
  FROM workspace.steam.eval_v4_respuestas
),
filas AS (
  SELECT id, texto, lista IS NULL AS formato_roto, pos + 1 AS puesto,
    r.nombre, r.cumple, r.motivo, r.evidencia
  FROM leidas LATERAL VIEW OUTER posexplode(lista) x AS pos, r
),
controladas AS (
  SELECT f.*,
    COALESCE(c.app_id IS NOT NULL, false) AS estaba_en_la_lista,
    COALESCE(exists(split(f.evidencia, '[,.!?]'), e -> length(trim(e)) > 3 AND contains(
      regexp_replace(lower(c.ficha), '\\s+', ' '),
      regexp_replace(lower(trim(BOTH ' "' FROM e)), '\\s+', ' '))), false) AS evidencia_real,
    COALESCE(NULLIF(trim(regexp_replace(
      regexp_replace(lower(f.nombre), '[®™©]', ''),
      '\\s*(\\b\\d+\\b|\\b[ivx]+\\b|:.*| - .*)', '')), ''), f.nombre) AS saga
  FROM filas f
  LEFT JOIN workspace.steam.eval_v4_candidatos c
    ON c.id = f.id AND lower(trim(c.nombre)) = lower(trim(f.nombre))
),
aprobadas AS (
  SELECT *, COALESCE(cumple, false) AND estaba_en_la_lista AND evidencia_real AS aprobada
  FROM controladas
),
por_saga AS (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY id, aprobada, saga ORDER BY puesto) AS nro_saga
  FROM aprobadas
)
SELECT *, aprobada AND nro_saga = 1
  AND SUM(CASE WHEN aprobada AND nro_saga = 1 THEN 1 ELSE 0 END)
    OVER (PARTITION BY id ORDER BY puesto ROWS UNBOUNDED PRECEDING) <= 5 AS se_recomienda
FROM por_saga;

-- COMMAND ----------

-- 6. Resumen por pedido
SELECT p.id, p.texto, p.evitar, p.falta_regla,
  array_join(transform(array_sort(collect_list(
    CASE WHEN r.se_recomienda THEN struct(r.puesto, r.nombre) END)), x -> x.nombre), ' | ') AS recomendados,
  array_join(transform(array_sort(collect_list(
    CASE WHEN NOT r.se_recomienda AND r.nombre IS NOT NULL THEN struct(r.puesto,
      concat(r.nombre, CASE
        WHEN r.formato_roto THEN ' (formato)'
        WHEN NOT COALESCE(r.cumple, false) THEN ' (no cumple)'
        WHEN NOT r.estaba_en_la_lista THEN ' (inventado)'
        WHEN NOT r.evidencia_real THEN ' (sin evidencia)'
        WHEN r.nro_saga > 1 THEN ' (saga repetida)'
        ELSE ' (ya hay 5)' END) AS nombre) END)), x -> x.nombre), ' | ') AS descartados
FROM workspace.steam.eval_v4_pedidos p
LEFT JOIN workspace.steam.eval_v4_resultados r ON r.id = p.id
GROUP BY p.id, p.texto, p.evitar, p.falta_regla
ORDER BY p.id;
