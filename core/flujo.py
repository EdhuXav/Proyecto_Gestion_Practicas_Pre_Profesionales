"""Reglas del proceso de prácticas laborales.

habilitado -> preferencia -> asignado -> docs_inicio -> memo_inicio -> en_practica -> cierre
-> memo_fin -> finalizado. La ayudantía de cátedra va de habilitado a ayudantia y memo_fin.

Lee con vistas y funciones y escribe con procedimientos (sql/programables/10_estudiante.sql y
12_flujo.sql). El único ORM que queda es el QuerySet temporal de visibles() y documentos_pendientes().
"""
from datetime import timedelta

from django.contrib import messages
from django.db import DatabaseError, transaction
from django.db.models.expressions import RawSQL
from django.shortcuts import redirect

from .bd import a_modelo, fila, filas, valor
from .models import Documento, Practica, RequisitoCarrera
from .utils import entero, falta_esquema, hoy, msg_bd, notificar, periodo_seleccionado

MAX_PDF = 5 * 1024 * 1024
DOCS_INICIO = ['anexo1', 'anexo2', 'anexo3', 'solicitud']
DOCS_CIERRE = ['documento_tecnico', 'informe_final']
DOCUMENTOS = {
    'anexo1': 'Anexo 1: Solicitud de prácticas laborales',
    'anexo2': 'Anexo 2: Cuaderno y planificación de actividades',
    'anexo3': 'Anexo 3: Carta de entendimiento',
    'solicitud': 'Solicitud de autorización',
    'informe_mensual': 'Informe mensual',
    'documento_tecnico': 'Documento técnico',
    'informe_final': 'Informe final de prácticas',
    'ayudantia': 'Certificación de ayudantía de cátedra',
}
ETAPAS = [  # (nombre en pantalla, estados en los que esa etapa está en curso)
    ('Lugar', {'habilitado', 'preferencia'}), ('Documentos', {'asignado'}),
    ('Resolución de inicio', {'docs_inicio', 'memo_inicio'}), ('Prácticas', {'en_practica'}),
    ('Resolución de fin', {'cierre', 'memo_fin'}),
]
ETAPAS_AYUDANTIA = [('Certificación', {'ayudantia'}), ('Resolución de reconocimiento', {'memo_fin'})]
TUTORIA = ('tutor_academico', 'coord_area')  # el coordinador de área puede suplir a la tutora


class Aviso(Exception):
    """Error de validación que se muestra al usuario."""


def procesar(request, acciones):
    """Ejecuta la acción enviada, deja el mensaje y vuelve a la misma página."""
    accion = acciones.get((request.POST.get('action') or '').strip())
    try:
        if not accion:
            raise Aviso('Acción no válida.')
        with transaction.atomic():
            mensaje = accion(request)
        messages.success(request, mensaje)
    except Aviso as exc:
        messages.error(request, str(exc))
    except DatabaseError as exc:
        if falta_esquema(exc):
            raise
        messages.error(request, msg_bd(exc))
    return redirect(request.get_full_path())


def avisar(usuario, evento, asunto, cuerpo, periodo_id):
    """Correo al usuario cuando la operación ya quedó guardada."""
    if usuario:
        transaction.on_commit(lambda: notificar(usuario, evento, asunto, f'Hola {usuario.nombres}, {cuerpo}', periodo_id))


def texto(request, campo, nombre, minimo=1, maximo=2000):
    valor = (request.POST.get(campo) or '').strip()
    if len(valor) < minimo:
        raise Aviso(f'{nombre}: escribe al menos {minimo} caracteres.' if minimo > 1 else f'{nombre}: es un dato obligatorio.')
    if len(valor) > maximo:
        raise Aviso(f'{nombre}: no puede superar {maximo} caracteres.')
    return valor


def leer_pdf(archivo):
    """(nombre, bytes) de un PDF subido, ya validado."""
    if not archivo:
        raise Aviso('Selecciona el archivo PDF.')
    if archivo.size > MAX_PDF:
        raise Aviso('El archivo supera el tamaño máximo de 5 MB.')
    datos = archivo.read()
    if not datos.startswith(b'%PDF'):
        raise Aviso('El archivo debe estar en formato PDF.')
    return archivo.name[-200:], datos


# ---------------------------------------------------------------------
# Expedientes
# ---------------------------------------------------------------------
def requisito(carrera_id):
    f = fila('SELECT * FROM v_requisito_carrera WHERE carrera_id = %s', [carrera_id])
    return a_modelo(RequisitoCarrera, f) if f else RequisitoCarrera(carrera_id=carrera_id)


def _claves(request):
    """[usuario, período elegido]: los parámetros con que la base decide qué puede ver."""
    periodo = periodo_seleccionado(request)
    return [request.usuario_actual.id, periodo.id if periodo else None]


def visibles(request, cualquier_periodo=False):
    """Expedientes que el usuario puede ver en el período elegido (la regla está en fn_practicas_visibles).

    Temporal: devuelve un QuerySet porque las vistas sin migrar le encadenan filtros y orden."""
    claves = [request.usuario_actual.id, None] if cualquier_periodo else _claves(request)
    return Practica.objects.select_related(
        'carrera', 'estudiante', 'empresa', 'convenio', 'tutor_laboral', 'asignado_por', 'pref_empresa',
        'memo_inicio', 'memo_fin', 'periodo').filter(
        pk__in=RawSQL('SELECT id FROM fn_practicas_visibles(%s, %s, %s)', [*claves, cualquier_periodo]))


def practica_de(request, pk, *estados):
    """Expediente del período elegido, bloqueado para modificarlo y en uno de los estados dados."""
    pk = entero(pk, 0)
    f = fila('SELECT * FROM fn_bloquear_practica(%s, %s, %s)',
             [*_claves(request), pk if 0 < pk < 2 ** 31 else 0])
    if not f:
        raise Aviso('El expediente no existe en el período elegido.')
    p = a_modelo(Practica, f)
    if estados and p.estado not in estados:
        raise Aviso(f'La acción no corresponde al estado actual del expediente ({p.get_estado_display()}).')
    return p


def practica_estudiante(request):
    """Expediente del estudiante en el período elegido; lo enlaza a su cuenta por la cédula."""
    claves = _claves(request)
    f = fila('SELECT v.* FROM fn_practica_estudiante(%s, %s) e JOIN v_practica_completa v ON v.id = e.id', claves)
    if not f:
        return None
    p = a_modelo(Practica, f)
    if not p.estudiante_id:
        valor('CALL sp_vincular_practica_estudiante(%s, %s)', claves)
        p.estudiante = request.usuario_actual
    return p


def cupos_usados(convenio_id, periodo_id, excluir=None):
    return valor('SELECT fn_cupos_usados(%s, %s, %s)', [convenio_id, periodo_id, excluir])


def pasos(p):
    """Etapas del proceso para la línea de avance."""
    etapas = ETAPAS_AYUDANTIA if p.modalidad == 'ayudantia' else ETAPAS
    actual = next((i for i, (_, e) in enumerate(etapas) if p.estado in e), len(etapas) if p.estado == 'finalizado' else -1)
    return [{'n': i + 1, 'nombre': n, 'clase': 'done' if i < actual else ('now' if i == actual else '')}
            for i, (n, _) in enumerate(etapas)]


# ---------------------------------------------------------------------
# Planificación: 240 horas sin feriados ni días no laborables
# ---------------------------------------------------------------------
def generar_plan(p, desde, horas, actividades=()):
    """Crea los días de trabajo necesarios para cubrir las horas y actualiza la fecha de fin.

    Usa el horario ya guardado del expediente.
    actividades: textos ya escritos, que se conservan en el mismo orden."""
    p.fecha_fin = valor('CALL sp_generar_plan(%s, %s, %s, %s, NULL)', [p.id, desde, horas, list(actividades)])


def _dias_plan(p):
    """Días del plan; usa los ya cargados en bloque (prefetch) para no consultar por cada estudiante."""
    cargados = getattr(p, '_prefetched_objects_cache', {}).get('plan')
    if cargados is not None:
        return cargados
    return filas('SELECT * FROM v_plan_actividad WHERE practica_id = %s ORDER BY fecha', [p.id])


def resumen_plan(p):
    """(días, horas planificadas, problemas) del plan de un expediente."""
    r = fila('SELECT total, problemas FROM fn_resumen_plan(%s)', [p.id])
    return filas('SELECT * FROM v_plan_actividad WHERE practica_id = %s ORDER BY fecha', [p.id]), r.total, r.problemas


def horas_a_la_fecha(p):
    """Horas que según la planificación ya debieron cumplirse."""
    if p.estado in ('cierre', 'memo_fin', 'finalizado'):
        return p.horas_totales
    return p.horas_reconocidas + sum(d.horas for d in _dias_plan(p)
                                     if d.fecha <= hoy() and (not p.reanudacion or d.fecha >= p.reanudacion))


# ---------------------------------------------------------------------
# Documentos
# ---------------------------------------------------------------------
def nombre_documento(tipo, numero=1):
    return f'{DOCUMENTOS[tipo]} n.º {numero}' if tipo == 'informe_mensual' else DOCUMENTOS[tipo]


def informes_requeridos(p):
    """[(numero, desde, hasta)]: un informe por cada mes (30 días) en el que hay días de trabajo."""
    if not p.fecha_inicio:
        return []
    meses = sorted({(d.fecha - p.fecha_inicio).days // 30 for d in _dias_plan(p)})
    return [(n, p.fecha_inicio + timedelta(days=30 * m), p.fecha_inicio + timedelta(days=30 * m + 29))
            for n, m in enumerate(meses, 1)]


def documentos_actuales(p):
    """Última versión de cada documento, sin el contenido: {(tipo, numero): Documento}."""
    return {(f.tipo, f.numero): a_modelo(Documento, f)
            for f in filas('SELECT * FROM v_documento_actual WHERE practica_id = %s ORDER BY id', [p.id])}


def lista_documentos(p):
    """Documentos que pide el proceso, con su última versión y si hoy se pueden subir."""
    actuales = documentos_actuales(p)
    return [{'tipo': f.tipo, 'numero': f.numero, 'nombre': f.nombre, 'etapa': f.etapa,
             'doc': actuales.get((f.tipo, f.numero)), 'puede_subir': f.puede_subir, 'espera': f.espera}
            for f in filas('SELECT * FROM fn_documentos_estudiante(%s, %s)', [p.id, hoy()])]


def avanzar(p):
    """Pasa a la siguiente etapa si ya están aprobados todos los documentos que pide la actual."""
    p.estado = valor('CALL sp_avanzar_practica(%s, %s, NULL)', [p.id, hoy()])


def rechazar_documento(p, d, observacion, usuario):
    d.revisado_en = valor('CALL sp_rechazar_documento(%s, %s, %s, NULL)', [d.id, observacion, usuario.id])
    d.estado, d.observacion, d.revisado_por = 'rechazado', observacion, usuario
    avisar(p.estudiante, 'Documento por corregir', 'Debes corregir un documento de tus prácticas',
           f'tu documento "{nombre_documento(d.tipo, d.numero)}" necesita correcciones: {observacion}', p.periodo_id)


def retirar(p, motivo):
    valor('CALL sp_retirar_practica(%s, %s)', [p.id, motivo])
    p.estado, p.motivo_retiro = 'retirado', motivo
    avisar(p.estudiante, 'Retiro de prácticas', 'Fuiste retirado del listado de prácticas',
           f'quedaste fuera del listado de prácticas de este período. Motivo: {motivo}', p.periodo_id)


def documentos_pendientes(request):
    """Documentos que esperan la revisión del usuario (la regla está en fn_documentos_pendientes).

    Temporal: devuelve un QuerySet porque las vistas sin migrar le encadenan filtros."""
    return Documento.objects.filter(
        pk__in=RawSQL('SELECT id FROM fn_documentos_pendientes(%s, %s)', _claves(request)))
