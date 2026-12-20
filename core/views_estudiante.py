"""Portal del estudiante: lugar de prácticas, planificación y documentos.

No usa el ORM: lee con vistas y funciones y escribe con procedimientos
(sql/programables/10_estudiante.sql). Los errores de validación de la base
llegan como DatabaseError y procesar() los muestra al usuario."""
import json
from types import SimpleNamespace

from django.db import transaction
from django.shortcuts import render

from .auth import requiere_rol
from .bd import fila, filas, valor
from .flujo import DOCS_INICIO, Aviso, leer_pdf, procesar, texto
from .utils import _enviar, entero, hoy, periodo_seleccionado
from .views_tutoria import HORARIOS

CAMPOS_CORRECCION = {'cedula': 'Cédula', 'nombres': 'Nombres', 'apellidos': 'Apellidos', 'carrera': 'Carrera'}
MAX_ENTERO = 2 ** 31 - 1


class Persona(str):
    """Nombre de una persona que además lleva su correo (para las plantillas)."""
    correo = ''


def _persona(nombre, correo):
    persona = Persona(nombre or '')
    persona.correo = correo or ''
    return persona


def _numero(request, campo, defecto=None):
    """Entero enviado en el formulario que cabe en un INTEGER de PostgreSQL."""
    n = entero(request.POST.get(campo), defecto)
    return n if n is None or abs(n) <= MAX_ENTERO else defecto


def _claves(request):
    """[usuario, período]: identifican el expediente en las funciones y procedimientos."""
    periodo = periodo_seleccionado(request)
    return [request.usuario_actual.id, periodo.id if periodo else None]


def _mi_practica(request):
    """Expediente del estudiante en el período elegido; lo enlaza a su cuenta por la cédula."""
    claves = _claves(request)
    p = fila('SELECT * FROM fn_practica_estudiante(%s, %s)', claves)
    if not p:
        return None
    if not p.estudiante_id:
        valor('CALL sp_vincular_practica_estudiante(%s, %s)', claves)
        p.estudiante_id = claves[0]
    # Nombres que usan las plantillas.
    p.get_estado_display = p.estado_nombre
    p.pref_empresa = SimpleNamespace(nombre=p.pref_empresa_nombre) if p.pref_empresa_id else None
    p.empresa = SimpleNamespace(
        nombre=p.empresa_nombre, actividad=p.empresa_actividad, direccion=p.empresa_direccion,
        sector=p.empresa_sector, ciudad=p.empresa_ciudad) if p.empresa_id else None
    p.tutor_laboral = _persona(p.tutor_laboral_nombre, p.tutor_laboral_correo)
    p.asignado_por = _persona(p.asignado_por_nombre, p.asignado_por_correo)
    return p


# ---------------------------------------------------------------------
# Correos
# ---------------------------------------------------------------------
def _notificar(usuario, evento, asunto, cuerpo, periodo_id):
    """Envía el correo y deja constancia (enviado o fallido) en la base."""
    estado, error = 'enviado', None
    try:
        _enviar(usuario.correo, asunto, cuerpo)
    except Exception as exc:  # fallo SMTP u otro
        estado, error = 'fallido', str(exc)[:300] or 'Error al enviar el correo'
    valor('CALL sp_registrar_notificacion(%s, %s, %s, %s, %s, %s, %s, %s)',
          [usuario.id, usuario.correo, evento, asunto, cuerpo, estado, error, periodo_id])


def _avisar(usuario, evento, asunto, cuerpo, periodo_id):
    """Correo al usuario cuando la operación ya quedó guardada."""
    transaction.on_commit(lambda: _notificar(usuario, evento, asunto, f'Hola {usuario.nombres}, {cuerpo}', periodo_id))


def _avisar_tutoria(expediente, mensaje, periodo_id):
    for u in filas('SELECT id, nombres, correo FROM v_tutor_academico_activo ORDER BY id'):
        _avisar(u, 'Preferencia de prácticas', f'Preferencia de {expediente}', mensaje, periodo_id)


# ---------------------------------------------------------------------
# Corrección de datos personales
# ---------------------------------------------------------------------
def crear_solicitud(request):
    """Pide a la coordinación corregir un dato personal."""
    campo = (request.POST.get('campo') or '').strip()
    if campo not in CAMPOS_CORRECCION:
        raise Aviso('Selecciona el dato que deseas corregir.')
    nuevo = texto(request, 'carrera_nueva' if campo == 'carrera' else 'valor_nuevo', 'Nuevo valor', maximo=80)
    justificacion = texto(request, 'justificacion', 'Justificación', 10)
    valor('CALL sp_solicitar_correccion(%s, %s, %s, %s, NULL)',
          [request.usuario_actual.id, campo, nuevo, justificacion])
    return 'Tu solicitud fue enviada a la Coordinación de Carrera.'


# ---------------------------------------------------------------------
# Lugar de prácticas
# ---------------------------------------------------------------------
def _preferir(request):
    claves = _claves(request)
    tipo, empresa_nueva = request.POST.get('preferencia'), None
    detalle = (request.POST.get('detalle') or '').strip()[:1000]
    if tipo == 'nueva':
        datos = [('Empresa', texto(request, 'empresa', 'Nombre de la empresa', 3, 150)),
                 ('Dirección', texto(request, 'direccion', 'Dirección', 3, 200)),
                 ('Contacto', texto(request, 'contacto', 'Persona de contacto y teléfono', 5, 200))]
        detalle = '\n'.join([f'{k}: {v}' for k, v in datos] + ([detalle] if detalle else []))
        empresa_nueva = datos[0][1]
    mensaje = valor('CALL sp_elegir_preferencia(%s, %s, %s, %s, %s, %s, %s, NULL)',
                    [*claves, tipo or '', _numero(request, 'empresa_id'), empresa_nueva, detalle, hoy()])
    p = fila('SELECT nombre_completo FROM fn_practica_estudiante(%s, %s)', claves)
    _avisar_tutoria(p.nombre_completo, f'{mensaje}.', claves[1])
    return 'Tu preferencia fue enviada a la tutora de prácticas, quien te asignará el lugar.'


def _ayudantia(request):
    claves, horas = _claves(request), _numero(request, 'horas', 0)
    nombre, datos = leer_pdf(request.FILES.get('archivo'))
    expediente = valor('CALL sp_solicitar_ayudantia(%s, %s, %s, %s, %s, NULL)', [*claves, horas, nombre, datos])
    _avisar_tutoria(expediente, f'{expediente} pide reconocer {horas} horas de ayudantía de cátedra.', claves[1])
    return 'Tu certificación de ayudantía fue enviada a la tutora de prácticas.'


def _volver_a_empresa(request):
    valor('CALL sp_retirar_ayudantia(%s, %s)', _claves(request))
    return 'Retiraste el pedido de ayudantía. Elige tu lugar de prácticas.'


def _rechazar_practica(request):
    claves, motivo = _claves(request), texto(request, 'motivo', 'Motivo', 10)
    expediente = valor('CALL sp_rechazar_practica(%s, %s, %s, NULL)', [*claves, motivo])
    _avisar(request.usuario_actual, 'Retiro de prácticas', 'Fuiste retirado del listado de prácticas',
            f'quedaste fuera del listado de prácticas de este período. Motivo: {motivo}', claves[1])
    _avisar_tutoria(expediente, f'{expediente} no realizará las prácticas en este período. Motivo: {motivo}', claves[1])
    return 'Registramos que no realizarás las prácticas en este período.'


@requiere_rol('estudiante')
def mi_lugar(request):
    if request.method == 'POST':
        return procesar(request, {'preferir': _preferir, 'ayudantia': _ayudantia, 'volver': _volver_a_empresa,
                                  'rechazar': _rechazar_practica})
    p = _mi_practica(request)
    if not p:
        return render(request, 'estudiante/sin_expediente.html')
    elige = p.estado in ('habilitado', 'preferencia')
    lugares = filas('SELECT * FROM fn_lugares_disponibles(%s, %s)', [p.periodo_id, hoy()]) if elige else []
    return render(request, 'estudiante/mi_lugar.html', {
        'p': p, 'elige': elige, 'lugares': lugares, 'horario': dict(HORARIOS).get(p.dias_laborales, ''),
        'puede_rechazar': p.estado in ('habilitado', 'preferencia', 'asignado', 'docs_inicio', 'memo_inicio', 'ayudantia')})


# ---------------------------------------------------------------------
# Planificación
# ---------------------------------------------------------------------
def _resumen_plan(practica_id):
    """Objeto con el total de horas planificadas y la lista de problemas."""
    return fila('SELECT total, problemas FROM fn_resumen_plan(%s)', [practica_id])


def _guardar_plan(request):
    claves = _claves(request)
    actividades = {k[4:]: v.strip()[:300] for k, v in request.POST.items() if k.startswith('act_')}
    valor('CALL sp_guardar_plan(%s, %s, %s)', [*claves, json.dumps(actividades)])
    p = fila('SELECT id FROM fn_practica_estudiante(%s, %s)', claves)
    faltan = _resumen_plan(p.id).problemas
    return 'Planificación guardada.' + (f' {faltan[0]}' if faltan else ' Ya puedes descargar y firmar el Anexo 2.')


def _regenerar_plan(request):
    fin = valor('CALL sp_regenerar_plan(%s, %s, NULL)', _claves(request))
    return f'Días recalculados sin feriados: terminas el {fin:%d/%m/%Y}.'


@requiere_rol('estudiante')
def mi_plan(request):
    if request.method == 'POST':
        return procesar(request, {'guardar': _guardar_plan, 'regenerar': _regenerar_plan})
    p = _mi_practica(request)
    if not p or not p.fecha_inicio:
        return render(request, 'estudiante/sin_expediente.html', {'p': p})
    resumen = _resumen_plan(p.id)
    return render(request, 'estudiante/mi_plan.html', {
        'p': p, 'dias': filas('SELECT * FROM v_plan_actividad WHERE practica_id = %s ORDER BY fecha', [p.id]),
        'total': resumen.total, 'problemas': resumen.problemas,
        'editable': valor('SELECT fn_plan_editable(%s)', [p.id]),
        'horario': dict(HORARIOS).get(p.dias_laborales, '')})


# ---------------------------------------------------------------------
# Documentos
# ---------------------------------------------------------------------
def _subir(request):
    nombre, datos = leer_pdf(request.FILES.get('archivo'))
    documento = valor('CALL sp_subir_documento(%s, %s, %s, %s, %s, %s, %s, %s, NULL)',
                      [*_claves(request), request.POST.get('tipo') or '', _numero(request, 'numero', 1),
                       _numero(request, 'horas', 0), nombre, datos, hoy()])
    return f'{documento} enviado a revisión.'


@requiere_rol('estudiante')
def mis_documentos(request):
    if request.method == 'POST':
        return procesar(request, {'subir': _subir})
    p = _mi_practica(request)
    if not p or (not p.fecha_inicio and p.modalidad == 'empresa'):
        return render(request, 'estudiante/sin_expediente.html', {'p': p})
    formatos = {f.tipo for f in filas('SELECT tipo FROM v_formato')}
    docs = filas('SELECT * FROM fn_documentos_estudiante(%s, %s)', [p.id, hoy()])
    plan_listo = p.modalidad == 'empresa' and not _resumen_plan(p.id).problemas
    for d in docs:
        d.doc = SimpleNamespace(id=d.doc_id, estado=d.doc_estado, observacion=d.doc_observacion) if d.doc_id else None
        d.formato = d.tipo in formatos
        d.generado = d.tipo in DOCS_INICIO and (d.tipo != 'anexo2' or plan_listo)
        d.falta_plan = d.tipo == 'anexo2' and not plan_listo
    return render(request, 'estudiante/mis_documentos.html', {'p': p, 'documentos': docs})
