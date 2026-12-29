"""Guarda cuánta gente está jugando ahora a los 100 juegos más jugados de Steam."""
import csv
import json
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

URL = "https://api.steampowered.com/ISteamChartsService/GetGamesByConcurrentPlayers/v1/"
COLUMNAS = ["fecha_utc", "puesto", "app_id", "jugadores", "pico_del_dia"]


def pedir():
    with urllib.request.urlopen(URL, timeout=30) as respuesta:
        juegos = json.load(respuesta)["response"]["ranks"]
    if len(juegos) < 50:
        raise ValueError(f"Steam devolvió solo {len(juegos)} juegos")
    return juegos


def guardar(juegos, carpeta, ahora):
    """Un archivo por día: cada corrida agrega sus filas al final."""
    archivo = Path(carpeta) / f"{ahora:%Y-%m-%d}.csv"
    archivo.parent.mkdir(parents=True, exist_ok=True)
    nuevo = not archivo.exists()
    with archivo.open("a", newline="", encoding="utf-8") as f:
        salida = csv.writer(f, lineterminator="\n")
        if nuevo:
            salida.writerow(COLUMNAS)
        for j in juegos:
            salida.writerow([f"{ahora:%Y-%m-%d %H:%M:%S}", j["rank"], j["appid"],
                             j["concurrent_in_game"], j["peak_in_game"]])
    return archivo


if __name__ == "__main__":
    destino = sys.argv[1] if len(sys.argv) > 1 else "jugadores"
    juegos = pedir()
    print(f"{len(juegos)} juegos guardados en {guardar(juegos, destino, datetime.now(timezone.utc))}")
