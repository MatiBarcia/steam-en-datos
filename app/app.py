import logging
import os
import re

import streamlit as st
from databricks import sql
from databricks.sdk.core import Config

from recomendador import recomendar

EJEMPLOS = [
    "juego cooperativo sin terror",
    "algo tranquilo para relajarme",
    "un juego corto para una tarde",
]


def consultar(consulta, parametros=None):
    cfg = Config()
    with sql.connect(
        server_hostname=re.sub(r"^https?://", "", cfg.host).rstrip("/"),
        http_path=f"/sql/1.0/warehouses/{os.environ['DATABRICKS_WAREHOUSE_ID']}",
        credentials_provider=lambda: cfg.authenticate,
    ) as conexion, conexion.cursor() as cursor:
        cursor.execute(consulta, parametros or {})
        columnas = [c[0] for c in cursor.description]
        return [dict(zip(columnas, fila)) for fila in cursor.fetchall()]


@st.cache_data(ttl=3600, show_spinner=False)
def leer_reglas():
    return consultar("SELECT palabra, tag FROM workspace.steam.reglas_evitar")


@st.cache_data(ttl=3600, show_spinner=False)
def buscar(pedido):
    return recomendar(pedido, consultar, leer_reglas())


def plano(texto):
    """Evita que un nombre como *NEW* se lea como formato."""
    return re.sub(r"([\\`*_\[\]#$~<>|:])", r"\\\1", str(texto))


def datos(juego):
    partes = [str(juego["anio"])] if juego["anio"] else []
    if juego["precio_usd"] is not None:
        partes.append("Gratis" if juego["precio_usd"] == 0 else f"USD {juego['precio_usd']:.2f}")
    if juego["pct_positivas"] is not None:
        partes.append(f"{juego['pct_positivas']:.0f}% de reseñas positivas")
    return " · ".join(partes)


st.set_page_config(page_title="Steam en datos", page_icon="🎮")
st.title("¿Qué jugamos?")
st.write("Contá qué tenés ganas de jugar, como se lo dirías a un amigo.")

if "pedido" not in st.session_state:
    st.session_state.pedido = ""

for columna, ejemplo in zip(st.columns(len(EJEMPLOS)), EJEMPLOS):
    if columna.button(ejemplo, use_container_width=True):
        st.session_state.pedido = ejemplo
        st.session_state.enviar = True

with st.form("busqueda", border=False):
    st.text_input("Tu pedido", key="pedido", max_chars=200, placeholder="mundo abierto para jugar con amigos")
    enviado = st.form_submit_button("Buscar juegos", type="primary")

pedido = st.session_state.pedido.strip()
if (enviado or st.session_state.pop("enviar", False)) and pedido:
    try:
        with st.spinner("Buscando entre los 5.000 juegos más populares de Steam..."):
            resultado = buscar(pedido)
    except Exception:
        logging.exception("Falló la búsqueda")
        st.error("No pude completar la búsqueda. Probá de nuevo en un minuto.")
        st.stop()

    for parte in resultado["sin_regla"]:
        st.warning(f"Todavía no sé filtrar «{plano(parte)}», así que puede aparecer algún juego con eso.")
    if not resultado["juegos"]:
        st.info("No encontré ningún juego que cumpla con eso. Probá con un pedido un poco más amplio.")
    for juego in resultado["juegos"]:
        with st.container(border=True):
            st.markdown(f"#### [{plano(juego['nombre'])}](https://store.steampowered.com/app/{juego['app_id']})")
            st.caption(datos(juego))
            st.write(plano(juego["motivo"]))
            st.caption(f"En su ficha: “{plano(juego['evidencia'])}”")
    with st.expander("Cómo lo busqué"):
        st.write(f"Búsqueda: {plano(resultado['busqueda'])}")
        st.write(f"Requisitos: {plano(', '.join(resultado['requisitos']))}")
        st.write(f"Tags evitados: {', '.join(resultado['evitar']) or 'ninguno'}")

st.caption("Datos de Steam al 6/12/2026, de Fronkon Games en Kaggle. Los precios pueden haber cambiado.")
