# Databricks notebook source
# Trae de GitHub los archivos de jugadores y arma las tablas. Se puede correr todas las veces que haga falta

import urllib.error
import urllib.request
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

ORIGEN = "https://raw.githubusercontent.com/MatiBarcia/steam-en-datos/datos/jugadores"
DESTINO = Path("/Volumes/workspace/steam/archivos/jugadores")
PRIMER_DIA = date(2026, 12, 29)

DESTINO.mkdir(exist_ok=True)
bajados = sorted(DESTINO.glob("*.csv"))

# El último archivo se vuelve a bajar, porque pudo haber quedado por la mitad
dia = date.fromisoformat(bajados[-1].stem) if bajados else PRIMER_DIA
while dia <= datetime.now(timezone.utc).date():
    try:
        with urllib.request.urlopen(f"{ORIGEN}/{dia}.csv", timeout=30) as respuesta:
            contenido = respuesta.read()
        (DESTINO / f"{dia}.csv").write_bytes(contenido)
        print(dia, "bajado")
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        print(dia, "sin datos")
    dia += timedelta(days=1)

# COMMAND ----------

# MAGIC %sql
# MAGIC CREATE OR REPLACE TABLE workspace.steam.bronze_jugadores AS
# MAGIC SELECT * FROM read_files(
# MAGIC   '/Volumes/workspace/steam/archivos/jugadores',
# MAGIC   format => 'csv', header => true,
# MAGIC   schema => 'fecha_utc TIMESTAMP, puesto INT, app_id BIGINT, jugadores BIGINT, pico_del_dia BIGINT'
# MAGIC );

# COMMAND ----------

# MAGIC %sql
# MAGIC -- Hora de Argentina y una sola medición por juego y hora (la última)
# MAGIC CREATE OR REPLACE TABLE workspace.steam.silver_jugadores AS
# MAGIC SELECT
# MAGIC   date_trunc('HOUR', from_utc_timestamp(fecha_utc, 'America/Argentina/Buenos_Aires')) AS hora,
# MAGIC   app_id, puesto, jugadores
# MAGIC FROM workspace.steam.bronze_jugadores
# MAGIC WHERE fecha_utc IS NOT NULL AND app_id IS NOT NULL
# MAGIC QUALIFY ROW_NUMBER() OVER (
# MAGIC   PARTITION BY app_id, date_trunc('HOUR', fecha_utc) ORDER BY fecha_utc DESC
# MAGIC ) = 1;

# COMMAND ----------

# MAGIC %sql
# MAGIC -- Una fila por juego y día. El promedio usa solo las horas en que estuvo entre los 100 primeros
# MAGIC CREATE OR REPLACE TABLE workspace.steam.gold_jugadores AS
# MAGIC SELECT
# MAGIC   to_date(j.hora) AS dia,
# MAGIC   j.app_id,
# MAGIC   COALESCE(MAX(g.nombre), concat('Sin nombre (', j.app_id, ')')) AS nombre,
# MAGIC   COUNT(*) AS horas_medidas,
# MAGIC   CAST(ROUND(AVG(j.jugadores)) AS BIGINT) AS promedio_jugadores,
# MAGIC   MAX(j.jugadores) AS maximo_jugadores,
# MAGIC   MIN(j.puesto) AS mejor_puesto
# MAGIC FROM workspace.steam.silver_jugadores j
# MAGIC LEFT JOIN workspace.steam.silver_games g ON g.app_id = j.app_id
# MAGIC GROUP BY to_date(j.hora), j.app_id;

# COMMAND ----------

# MAGIC %sql
# MAGIC SELECT * FROM workspace.steam.gold_jugadores ORDER BY dia DESC, maximo_jugadores DESC;
