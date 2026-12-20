"""Acceso a la base sin ORM: lecturas por vistas o funciones y escrituras con CALL."""
from types import SimpleNamespace

from django.db import connection


def filas(sql, params=()):
    """Todas las filas, cada una como objeto con un atributo por columna."""
    with connection.cursor() as cur:
        cur.execute(sql, params)
        columnas = [c[0] for c in cur.description]
        return [SimpleNamespace(**dict(zip(columnas, f))) for f in cur.fetchall()]


def fila(sql, params=()):
    """Primera fila o None."""
    return next(iter(filas(sql, params)), None)


def valor(sql, params=()):
    """Primera columna de la primera fila; en un CALL, su parámetro INOUT. None si no devuelve nada."""
    with connection.cursor() as cur:
        cur.execute(sql, params)
        f = cur.fetchone() if cur.description else None
    return f[0] if f else None


def a_modelo(modelo, f):
    """Carga una fila ya leída en un modelo, sin consultar la base.

    Las columnas relacion__campo cargan también el objeto relacionado (p.empresa.nombre).
    Temporal: los módulos que aún usan el ORM necesitan instancias para sus filtros y relaciones."""
    datos, campos, valores, relaciones = vars(f), [], [], {}
    for c in modelo._meta.concrete_fields:
        clave = next((k for k in (c.attname, c.column) if k in datos), None)
        if not clave:
            continue
        campos.append(c.attname)
        valores.append(datos[clave])
        prefijo = f'{c.name}__'
        sub = {k[len(prefijo):]: v for k, v in datos.items() if k.startswith(prefijo)}
        if sub:
            relaciones[c.name] = None if datos[clave] is None else a_modelo(
                c.related_model, SimpleNamespace(**sub, **{c.target_field.attname: datos[clave]}))
    objeto = modelo.from_db(connection.alias, campos, valores)
    for nombre, relacionado in relaciones.items():
        setattr(objeto, nombre, relacionado)
    return objeto
