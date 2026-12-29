"""Busca juegos por significado, deja que el LLM elija y controla lo que contesta."""
import json
import re

MODELO = "databricks-llama-4-maverick"
MAXIMO = 5

EXCLUSION = re.compile(r",?\s*\b(?:sin|nada de|no quiero)\b([^,.]*)", re.IGNORECASE)

TRADUCIR = (
    "Translate this video game request into one short English sentence describing the game. "
    "Keep the exact meaning and do not add anything that is not in the request. "
    "Reply only with the sentence. Request: "
)

EVALUAR = """Sos un evaluador estricto de videojuegos. Usá SOLO los juegos de la lista y lo que dicen sus fichas.
Elegí los 8 más cercanos al pedido, del mejor al peor, de sagas distintas, y decidí con honestidad si cada uno lo cumple.
"cumple" es true solo si la ficha respalda todos los requisitos concretos (género, tema, duración, precio, jugadores); si falta alguno, es false.
Parecerse en el tema no alcanza. Las situaciones de uso, como charlar con amigos o jugar después del trabajo, no necesitan prueba.
Si se pide una cantidad de jugadores, sirven los juegos que permiten esa cantidad o más.
No agregues requisitos que el pedido no tiene.
En "motivo" no afirmes nada que la ficha no diga.
En "evidencia" copiá textual, en el idioma original, una frase corta o tags de la ficha que demuestren lo que se pidió.
Respondé SOLO un array JSON, sin texto antes ni después, con este formato:
[{"nombre": "nombre exacto de la ficha", "cumple": true, "motivo": "una frase en español rioplatense", "evidencia": "texto copiado"}]
"""

BUSCAR = """
SELECT s.app_id, s.nombre, s.anio, s.precio_usd, s.pct_positivas, s.ficha, g.tags
FROM vector_search(
  index => 'workspace.steam.fichas_index',
  query_text => :busqueda,
  num_results => 50) s
JOIN workspace.steam.gold_juegos g ON g.app_id = s.app_id
ORDER BY s.search_score DESC
"""


def separar(pedido):
    """Divide el pedido en lo que se quiere y lo que no."""
    no_quiere = [m.strip().lower() for m in EXCLUSION.findall(pedido) if m.strip()]
    quiere = EXCLUSION.sub("", pedido).strip(" ,.")
    return quiere or pedido, no_quiere


def tags_a_evitar(no_quiere, reglas):
    """Devuelve los tags a evitar y las exclusiones que ninguna regla cubre."""
    evitar, sin_regla = set(), []
    for parte in no_quiere:
        tags = {r["tag"] for r in reglas if r["palabra"] in parte}
        evitar |= tags
        if not tags:
            sin_regla.append(parte)
    return evitar, sin_regla


def filtrar(juegos, evitar):
    def sirve(j):
        tags = [t.lower() for t in (j["tags"] if j["tags"] is not None else [])]
        if any(e in t for t in tags for e in evitar):
            return False
        return not re.search(r"friend.{0,2} pass", j["nombre"].lower())
    return [j for j in juegos if sirve(j)][:30]


def armar_prompt(pedido, juegos):
    fichas = "\n---\n".join(
        f"{j['ficha'][:1500]}\nPrice USD: {_dato(j['precio_usd'])}\nPositive reviews: {_dato(j['pct_positivas'])}"
        for j in juegos)
    return f"{EVALUAR}\nPEDIDO: {pedido}\n\nJUEGOS:\n{fichas}"


def leer_respuesta(texto):
    encontrado = re.search(r"\[.*\]", texto or "", re.DOTALL)
    if not encontrado:
        raise ValueError("El modelo no respondió en el formato pedido")
    return [x for x in json.loads(encontrado.group()) if isinstance(x, dict)]


def controlar(respuestas, juegos):
    """Se queda con los que existen, tienen evidencia real y no repiten saga."""
    elegidos, sagas = [], set()
    for r in respuestas:
        juego = _buscar_juego(str(r.get("nombre", "")), juegos)
        if juego is None or r.get("cumple") is not True:
            continue
        evidencia = evidencia_real(r.get("evidencia"), juego["ficha"])
        if not evidencia:
            continue
        saga = _saga(juego["nombre"])
        if saga in sagas:
            continue
        sagas.add(saga)
        elegidos.append({**juego, "motivo": str(r.get("motivo") or ""), "evidencia": evidencia})
        if len(elegidos) == MAXIMO:
            break
    return elegidos


def evidencia_real(evidencia, ficha):
    """Devuelve solo las partes de lo citado que están en la ficha."""
    ficha = _espacios(ficha)
    partes = [p.strip(' "') for p in re.split(r"[,.!?]", _texto(evidencia))]
    return ", ".join(p for p in partes if len(p) >= 3 and _espacios(p) in ficha)


def recomendar(pedido, consultar, reglas):
    """consultar(sql, parametros) devuelve una lista de diccionarios."""
    def llm(prompt):
        return consultar(f"SELECT ai_query('{MODELO}', :prompt) AS r", {"prompt": prompt})[0]["r"]

    quiere, no_quiere = separar(pedido)
    evitar, sin_regla = tags_a_evitar(no_quiere, reglas)
    busqueda = llm(TRADUCIR + quiere)
    # Si una exclusión no tiene regla, el modelo no la ve: si no, asegura que se cumple sin saberlo
    cubiertas = [p for p in no_quiere if p not in sin_regla]
    a_evaluar = ", ".join([quiere] + [f"sin {p}" for p in cubiertas])
    juegos = filtrar(consultar(BUSCAR, {"busqueda": busqueda}), evitar)
    elegidos = controlar(leer_respuesta(llm(armar_prompt(a_evaluar, juegos))), juegos) if juegos else []
    return {"juegos": elegidos, "busqueda": busqueda, "evitar": sorted(evitar), "sin_regla": sin_regla}


def _dato(valor):
    return "unknown" if valor is None else valor


def _texto(valor):
    return ", ".join(map(str, valor)) if isinstance(valor, list) else str(valor or "")


def _espacios(texto):
    return re.sub(r"\s+", " ", texto.lower()).strip()


def _normal(nombre):
    return re.sub(r"[\W_]+", "", re.sub(r"[®™©]", "", nombre.lower()))


def _buscar_juego(nombre, juegos):
    buscado = _normal(nombre)
    if not buscado:
        return None
    for j in juegos:
        if _normal(j["nombre"]) == buscado:
            return j
    # El modelo a veces saltea un prefijo, como "[Chilla's Art]"
    for j in juegos:
        if len(buscado) >= 8 and _normal(j["nombre"]).endswith(buscado):
            return j
    return None


def _saga(nombre):
    limpio = re.sub(r"[®™©]", "", nombre.lower())
    return re.sub(r"\s*(\b\d+\b|\b[ivx]+\b|:.*| - .*)", "", limpio).strip() or limpio