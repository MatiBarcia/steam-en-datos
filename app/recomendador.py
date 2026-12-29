"""Busca juegos por significado, deja que el LLM elija y controla lo que contesta."""
import json
import re

MODELO = "databricks-llama-4-maverick"
MAXIMO = 5

EXCLUSION = re.compile(r",?\s*\b(?:sin|nada de|no quiero)\b([^,.]*)", re.IGNORECASE)

ENTENDER = """Read this video game request and reply ONLY with one JSON object, no other text:
{"busqueda": "...", "requisitos": ["..."]}
"busqueda": one short English sentence describing the game. Keep the exact meaning and add nothing.
"requisitos": that same sentence split into short English phrases, one idea each. Together they must cover every idea in the sentence: what you do, theme, setting, difficulty, length, price, players. Do not repeat an idea, do not add ideas that are not in the request, and skip the word game. Leave out when the person will play.
Request: """

EVALUAR = """Sos un evaluador estricto de videojuegos. Usá SOLO los juegos de la lista y lo que dicen sus fichas.
Elegí los 8 más cercanos al pedido, del mejor al peor, de sagas distintas.
Para cada juego revisá los requisitos uno por uno, en orden, y armá la lista "pruebas" con un elemento por requisito:
- Si la ficha lo demuestra, copiá textual y en el idioma original la frase corta o el tag que lo demuestra.
- Si no lo demuestra, o habla de algo parecido pero distinto, poné null. Es normal que haya muchos null.
Si se pide una cantidad de jugadores, sirven los juegos que permiten esa cantidad o más.
"cumple" es true solo si no hay ningún null y el juego no contradice el pedido.
En "motivo" explicá en una frase, en español rioplatense, cómo cumple lo pedido. No menciones nada que no se haya pedido.
Respondé SOLO un array JSON, sin texto antes ni después, con este formato:
[{"nombre": "nombre exacto de la ficha", "pruebas": ["texto copiado", null], "cumple": false, "motivo": "una frase"}]
"""

REVISAR = """You check evidence about video games. For each numbered pair, decide if the quoted text, by itself, directly shows the requirement. Synonyms, translations and more specific cases count. A generic word, a broader category or a related topic does NOT count.
Reply ONLY with a JSON array of the numbers that pass, no other text.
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


def armar_prompt(pedido, requisitos, juegos):
    lista = "\n".join(f"{n}. {r}" for n, r in enumerate(requisitos, 1))
    fichas = "\n---\n".join(
        f"{j['ficha'][:1500]}\n{_precio(j)}\nPositive reviews: {_dato(j['pct_positivas'])}" for j in juegos)
    return f"{EVALUAR}\nPEDIDO: {pedido}\nREQUISITOS:\n{lista}\n\nJUEGOS:\n{fichas}"


def leer_json(texto, inicio):
    """Lee el primer JSON de la respuesta: a veces el modelo manda dos seguidos."""
    desde = (texto or "").find(inicio)
    if desde < 0:
        raise ValueError("El modelo no respondió en el formato pedido")
    return json.JSONDecoder().raw_decode(texto[desde:])[0]


def leer_pedido(texto, quiere):
    """Lee la búsqueda y los requisitos. Si no vino ninguno, el requisito es el pedido entero."""
    datos = leer_json(texto, "{")
    busqueda = str(datos.get("busqueda") or quiere)
    requisitos = [str(r) for r in datos.get("requisitos") or [] if r]
    return busqueda, requisitos or [busqueda]


def con_pruebas(respuestas, juegos, cantidad):
    """Se queda con los que existen y citan algo real de su ficha para cada requisito."""
    candidatos = []
    for r in respuestas:
        juego = _buscar_juego(str(r.get("nombre", "")), juegos) if isinstance(r, dict) else None
        if juego is None or r.get("cumple") is not True:
            continue
        citadas = r.get("pruebas") if isinstance(r.get("pruebas"), list) else []
        ficha = f"{juego['ficha']}\n{_precio(juego)}"
        pruebas = [evidencia_real(p, ficha) for p in citadas[:cantidad]]
        if len(pruebas) == cantidad and all(pruebas):
            candidatos.append((juego, pruebas, str(r.get("motivo") or "")))
    return candidatos


def revisar(candidatos, requisitos, llm):
    """Que la cita exista no alcanza: tiene que demostrar lo que se pidió."""
    pares = list(dict.fromkeys(par for _, pruebas, _ in candidatos for par in zip(requisitos, pruebas)))
    if not pares:
        return []
    lista = "\n".join(f"{n}. Requirement: {r}. Text: {p}" for n, (r, p) in enumerate(pares, 1))
    numeros = leer_json(llm(REVISAR + lista), "[")
    validos = {par for n, par in enumerate(pares, 1) if n in numeros}
    return [c for c in candidatos if all(par in validos for par in zip(requisitos, c[1]))]


def elegir(candidatos):
    """Hasta cinco juegos, uno por saga."""
    elegidos, sagas = [], set()
    for juego, pruebas, motivo in candidatos:
        saga = _saga(juego["nombre"])
        if saga in sagas:
            continue
        sagas.add(saga)
        elegidos.append({**juego, "motivo": motivo, "evidencia": ", ".join(dict.fromkeys(pruebas))})
    return elegidos[:MAXIMO]


def evidencia_real(evidencia, ficha):
    """Devuelve solo las partes de lo citado que están en la ficha."""
    ficha = _espacios(ficha)
    partes = [p.strip(' "') for p in re.split(r"[,!?]|\.(?!\d)", _texto(evidencia))]
    return ", ".join(p for p in partes if len(p) >= 3 and _espacios(p) in ficha)


def recomendar(pedido, consultar, reglas):
    """consultar(sql, parametros) devuelve una lista de diccionarios."""
    def llm(prompt):
        # Con temperatura 0 el modelo contesta casi siempre lo mismo
        consulta = f"SELECT ai_query('{MODELO}', :prompt, modelParameters => named_struct('temperature', 0.0)) AS r"
        return consultar(consulta, {"prompt": prompt})[0]["r"]

    quiere, no_quiere = separar(pedido)
    evitar, sin_regla = tags_a_evitar(no_quiere, reglas)
    busqueda, requisitos = leer_pedido(llm(ENTENDER + quiere), quiere)
    # Si una exclusión no tiene regla, el modelo no la ve: si no, asegura que se cumple sin saberlo
    cubiertas = [p for p in no_quiere if p not in sin_regla]
    a_evaluar = ", ".join([quiere] + [f"sin {p}" for p in cubiertas])
    juegos = filtrar(consultar(BUSCAR, {"busqueda": busqueda}), evitar)
    elegidos = []
    if juegos:
        respuestas = leer_json(llm(armar_prompt(a_evaluar, requisitos, juegos)), "[")
        elegidos = elegir(revisar(con_pruebas(respuestas, juegos, len(requisitos)), requisitos, llm))
    return {"juegos": elegidos, "busqueda": busqueda, "requisitos": requisitos,
            "evitar": sorted(evitar), "sin_regla": sin_regla}


def _precio(juego):
    if juego["precio_usd"] is None:
        return "Price: unknown"
    return "Price: free" if juego["precio_usd"] == 0 else f"Price: {juego['precio_usd']} USD"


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