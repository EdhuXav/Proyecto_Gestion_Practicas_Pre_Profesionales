"""Portal del estudiante: lugar de prácticas, planificación y documentos."""
from django.db import connection
from django.shortcuts import render

from .auth import registrar_bitacora, requiere_rol
from .flujo import (
    DOCS_INICIO, Aviso, avisar, generar_plan, guardar_documento, lista_documentos, nombre_documento,
    practica_de, practica_estudiante, procesar, resumen_plan, retirar, texto,
)
from .models import Carrera, Convenio, Empresa, Formato, SolicitudCorreccion, Usuario
from .utils import entero, hoy
from .views_tutoria import HORARIOS, usos_por_convenio

CAMPOS_CORRECCION = {'cedula': 'Cédula', 'nombres': 'Nombres', 'apellidos': 'Apellidos', 'carrera': 'Carrera'}


def crear_solicitud(request):
    """Pide a la coordinación corregir un dato personal."""
    usuario = request.usuario_actual
    campo = (request.POST.get('campo') or '').strip()
    if campo not in CAMPOS_CORRECCION:
        raise Aviso('Selecciona el dato que deseas corregir.')
    nuevo = texto(request, 'carrera_nueva' if campo == 'carrera' else 'valor_nuevo', 'Nuevo valor', maximo=80)
    justificacion = texto(request, 'justificacion', 'Justificación', 10)
    if SolicitudCorreccion.objects.filter(estudiante=usuario, campo=campo, estado='pendiente').exists():
        raise Aviso('Ya tienes una solicitud pendiente para ese dato.')
    if campo == 'cedula':
        with connection.cursor() as cur:
            cur.execute('SELECT fn_validar_cedula(%s)', [nuevo])
            if not cur.fetchone()[0]:
                raise Aviso('La cédula ingresada no es válida.')
        anterior = usuario.cedula
    elif campo == 'carrera':
        carrera = Carrera.objects.filter(pk=entero(nuevo, 0)).first()
        if not carrera:
            raise Aviso('La carrera seleccionada no es válida.')
        if carrera.id == usuario.carrera_id:
            raise Aviso('Esa ya es tu carrera actual.')
        anterior, nuevo = usuario.carrera.nombre if usuario.carrera_id else '', str(carrera.id)
    else:
        anterior = getattr(usuario, campo)
        if nuevo == anterior:
            raise Aviso('El nuevo valor es igual al actual.')
    s = SolicitudCorreccion.objects.create(estudiante=usuario, campo=campo, valor_anterior=anterior, valor_nuevo=nuevo,
                                           estado='pendiente', justificacion=justificacion)
    registrar_bitacora(usuario.id, 'SOLICITAR', 'solicitud_correccion', s.id, f'Corrección de {campo}')
    return 'Tu solicitud fue enviada a la Coordinación de Carrera.'


def _mia(request, *estados):
    p = practica_estudiante(request)
    if not p:
        raise Aviso('No tienes un expediente en este período.')
    return practica_de(request, p.id, *estados)


# ---------------------------------------------------------------------
# Lugar de prácticas
# ---------------------------------------------------------------------
def _avisar_tutoria(p, mensaje):
    for u in Usuario.objects.filter(rol='tutor_academico', activo=True):
        avisar(u, 'Preferencia de prácticas', f'Preferencia de {p}', mensaje, p.periodo_id)


def _preferir(request):
    p = _mia(request, 'habilitado', 'preferencia')
    tipo, empresa = request.POST.get('preferencia'), None
    detalle = (request.POST.get('detalle') or '').strip()[:1000]
    if tipo == 'convenio':
        empresa = next((e for e in _lugares(p) if e.id == entero(request.POST.get('empresa_id'))), None)
        if not empresa:
            raise Aviso('Ese lugar ya no está disponible.')
        dicho = f'prefiere {empresa.nombre}'
    elif tipo == 'nueva':
        datos = [('Empresa', texto(request, 'empresa', 'Nombre de la empresa', 3, 150)),
                 ('Dirección', texto(request, 'direccion', 'Dirección', 3, 200)),
                 ('Contacto', texto(request, 'contacto', 'Persona de contacto y teléfono', 5, 200))]
        detalle = '\n'.join([f'{k}: {v}' for k, v in datos] + ([detalle] if detalle else []))
        dicho = f'propone una empresa sin convenio ({datos[0][1]})'
    elif tipo == 'tutora':
        dicho = 'pide que tú decidas el lugar'
    else:
        raise Aviso('Selecciona una opción.')
    p.preferencia, p.pref_empresa, p.pref_detalle, p.estado = tipo, empresa, detalle or None, 'preferencia'
    p.save(update_fields=['preferencia', 'pref_empresa', 'pref_detalle', 'estado'])
    registrar_bitacora(request.usuario_actual.id, 'ELEGIR', 'practica', p.id, f'{p} {dicho}')
    _avisar_tutoria(p, f'{p} {dicho}.')
    return 'Tu preferencia fue enviada a la tutora de prácticas, quien te asignará el lugar.'


def _ayudantia(request):
    p = _mia(request, 'habilitado', 'preferencia')
    horas = _horas_ayudantia(request, p)
    p.modalidad, p.estado = 'ayudantia', 'ayudantia'
    p.preferencia = p.pref_empresa = p.pref_detalle = None
    p.save()
    d = guardar_documento(p, 'ayudantia', 1, request.FILES.get('archivo'), horas)
    registrar_bitacora(request.usuario_actual.id, 'SUBIR', 'documento', d.id, f'Ayudantía de cátedra de {p}')
    _avisar_tutoria(p, f'{p} pide reconocer {horas} horas de ayudantía de cátedra.')
    return 'Tu certificación de ayudantía fue enviada a la tutora de prácticas.'


def _horas_ayudantia(request, p):
    horas = entero(request.POST.get('horas'), 0)
    if not p.horas_totales <= horas <= 5000:
        raise Aviso(f'La ayudantía debe cubrir al menos {p.horas_totales} horas.')
    return horas


def _volver_a_empresa(request):
    p = _mia(request, 'ayudantia')
    p.modalidad, p.estado = 'empresa', 'habilitado'
    p.save(update_fields=['modalidad', 'estado'])
    p.documentos.filter(tipo='ayudantia', estado='pendiente').update(estado='rechazado', observacion='El estudiante retiró el pedido.')
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'practica', p.id, f'{p} retiró su pedido de ayudantía')
    return 'Retiraste el pedido de ayudantía. Elige tu lugar de prácticas.'


def _rechazar_practica(request):
    p = _mia(request, 'habilitado', 'preferencia', 'asignado', 'docs_inicio', 'memo_inicio', 'ayudantia')
    retirar(p, texto(request, 'motivo', 'Motivo', 10))
    registrar_bitacora(request.usuario_actual.id, 'RETIRAR', 'practica', p.id, f'{p} rechazó la práctica: {p.motivo_retiro}')
    _avisar_tutoria(p, f'{p} no realizará las prácticas en este período. Motivo: {p.motivo_retiro}')
    return 'Registramos que no realizarás las prácticas en este período.'


def _lugares(p):
    """Departamentos de la universidad y empresas con convenio vigente, con sus cupos libres."""
    usos, convenios = usos_por_convenio(p.periodo), {}
    for c in Convenio.objects.filter(fecha_inicio__lte=hoy(), fecha_fin__gte=hoy()):
        convenios.setdefault(c.empresa_id, []).append(c)
    lugares = []
    for e in Empresa.objects.order_by('nombre'):
        cs = convenios.get(e.id, [])
        if not cs and not e.es_interna:
            continue
        limitado = cs and not e.es_interna and all(c.cupos for c in cs)
        e.libres = sum(max(0, c.cupos - usos.get(c.id, 0)) for c in cs) if limitado else None
        lugares.append(e)
    return lugares


@requiere_rol('estudiante')
def mi_lugar(request):
    if request.method == 'POST':
        return procesar(request, {'preferir': _preferir, 'ayudantia': _ayudantia, 'volver': _volver_a_empresa,
                                  'rechazar': _rechazar_practica})
    p = practica_estudiante(request)
    if not p:
        return render(request, 'estudiante/sin_expediente.html')
    elige = p.estado in ('habilitado', 'preferencia')
    return render(request, 'estudiante/mi_lugar.html', {
        'p': p, 'elige': elige, 'lugares': _lugares(p) if elige else [], 'horario': dict(HORARIOS).get(p.dias_laborales, ''),
        'puede_rechazar': p.estado in ('habilitado', 'preferencia', 'asignado', 'docs_inicio', 'memo_inicio', 'ayudantia')})


# ---------------------------------------------------------------------
# Planificación
# ---------------------------------------------------------------------
def _plan_editable(p):
    """Se edita hasta que se apruebe el Anexo 2 y, si hubo un imprevisto, desde que retoma las prácticas."""
    if p.estado == 'asignado':
        return not p.documentos.filter(tipo='anexo2', estado__in=('pendiente', 'aprobado')).exists()
    return p.estado == 'en_practica' and bool(p.reanudacion)


def _mi_plan_editable(request):
    p = _mia(request, 'asignado', 'en_practica')
    if not _plan_editable(p):
        raise Aviso('La planificación ya fue entregada. Si debes cambiarla, pide a la tutora que te devuelva el Anexo 2.')
    return p


def _guardar_plan(request):
    p = _mi_plan_editable(request)
    dias = p.plan.filter(fecha__gte=p.reanudacion) if p.reanudacion else p.plan.all()
    cambios = []
    for d in dias:
        nueva = request.POST.get(f'act_{d.id}')
        if nueva is not None and nueva.strip()[:300] != d.actividad:
            d.actividad = nueva.strip()[:300]
            cambios.append(d)
    p.plan.model.objects.bulk_update(cambios, ['actividad'])
    faltan = resumen_plan(p)[2]
    return 'Planificación guardada.' + (f' {faltan[0]}' if faltan else ' Ya puedes descargar y firmar el Anexo 2.')


def _regenerar_plan(request):
    p = _mi_plan_editable(request)
    desde = p.reanudacion or p.fecha_inicio
    actividades = list(p.plan.filter(fecha__gte=desde).order_by('fecha').values_list('actividad', flat=True))
    generar_plan(p, desde, p.horas_totales - p.horas_reconocidas, actividades)
    return f'Días recalculados sin feriados: terminas el {p.fecha_fin:%d/%m/%Y}.'


@requiere_rol('estudiante')
def mi_plan(request):
    if request.method == 'POST':
        return procesar(request, {'guardar': _guardar_plan, 'regenerar': _regenerar_plan})
    p = practica_estudiante(request)
    if not p or not p.fecha_inicio:
        return render(request, 'estudiante/sin_expediente.html', {'p': p})
    dias, total, problemas = resumen_plan(p)
    return render(request, 'estudiante/mi_plan.html', {
        'p': p, 'dias': dias, 'total': total, 'problemas': problemas, 'editable': _plan_editable(p),
        'horario': dict(HORARIOS).get(p.dias_laborales, '')})


# ---------------------------------------------------------------------
# Documentos
# ---------------------------------------------------------------------
def _subir(request):
    p = _mia(request)
    tipo, numero = request.POST.get('tipo'), entero(request.POST.get('numero'), 1)
    pedido = next((d for d in lista_documentos(p) if (d['tipo'], d['numero']) == (tipo, numero)), None)
    if not pedido or not pedido['puede_subir']:
        raise Aviso('Ese documento no se puede subir en este momento.')
    if tipo == 'anexo2':
        problemas = resumen_plan(p)[2]
        if problemas:
            raise Aviso(f'Antes de subir el Anexo 2 corrige tu planificación. {problemas[0]}')
    horas = _horas_ayudantia(request, p) if tipo == 'ayudantia' else None
    nuevo = guardar_documento(p, tipo, numero, request.FILES.get('archivo'), horas)
    # La versión anterior sin revisar se reemplaza para que no quede pendiente dos veces.
    p.documentos.filter(tipo=tipo, numero=numero, estado='pendiente').exclude(pk=nuevo.pk).delete()
    registrar_bitacora(request.usuario_actual.id, 'SUBIR', 'documento', nuevo.id, f'{nombre_documento(tipo, numero)} de {p}')
    return f'{nombre_documento(tipo, numero)} enviado a revisión.'


@requiere_rol('estudiante')
def mis_documentos(request):
    if request.method == 'POST':
        return procesar(request, {'subir': _subir})
    p = practica_estudiante(request)
    if not p or (not p.fecha_inicio and p.modalidad == 'empresa'):
        return render(request, 'estudiante/sin_expediente.html', {'p': p})
    formatos = set(Formato.objects.values_list('tipo', flat=True))
    docs = lista_documentos(p)
    plan_listo = p.modalidad == 'empresa' and not resumen_plan(p)[2]
    for d in docs:
        d['formato'] = d['tipo'] in formatos
        d['generado'] = d['tipo'] in DOCS_INICIO and (d['tipo'] != 'anexo2' or plan_listo)
        d['falta_plan'] = d['tipo'] == 'anexo2' and not plan_listo
    return render(request, 'estudiante/mis_documentos.html', {'p': p, 'documentos': docs})
