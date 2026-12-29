-- Databricks notebook source
-- Subir games.csv al volume antes de correr la tabla

CREATE SCHEMA IF NOT EXISTS workspace.steam;

-- COMMAND ----------

CREATE VOLUME IF NOT EXISTS workspace.steam.archivos;

-- COMMAND ----------

CREATE OR REPLACE TABLE workspace.steam.bronze_games
TBLPROPERTIES ('delta.columnMapping.mode' = 'name')
AS SELECT * FROM read_files(
  '/Volumes/workspace/steam/archivos/games.csv',
  format => 'csv', header => true,
  multiLine => true, escape => '"'
);
