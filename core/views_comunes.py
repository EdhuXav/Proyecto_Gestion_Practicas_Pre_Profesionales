"""Páginas compartidas por los roles: inicio, expediente, matriz, imprevistos y descargas.

No usa el ORM: lee con vistas y funciones y escribe con procedimientos (sql/programables/13_comunes.sql
y los anteriores). Los modelos solo sirven de contenedor: a_modelo los carga sin consultar la base."""
import csv
import mimetypes

from django.http import Http404, HttpResponse
from django.shortcuts import render
from django.urls import reverse

from .auth import registrar_bitacora, requiere_rol
from .bd import a_modelo, fila, filas, valor
from .flujo import (
    DOCS_INICIO, TUTORIA, Aviso, avanzar, avisar, documentos_actuales, horas_a_la_fecha, lista_documentos,
    nombre_documento, pasos, practica_de, practica_estudiante, procesar, rechazar_documento, resumen_plan, retirar, texto,
)
from .models import Imprevisto, Memo, Practica, Resolucion, Visita
from .pdf import anexo, memo_pdf, resolucion_pdf
from .utils import entero, es_solo_lectura, hoy, parse_fecha, periodo_seleccionado
from .views_estudiante import CAMPOS_CORRECCION, MAX_ENTERO, crear_solicitud
from .views_tutoria import ACCIONES_PRACTICA, POR_VENCER_DIAS

ROLES_PROCESO = ('estudiante', 'tutor_laboral', 'coordinador', *TUTORIA)
ORDEN_IMPREVISTO = {'reportado': 'Espera al tutor laboral', 'confirmado': 'Espera a la tutora de prácticas',
                    'elevado': 'Espera a coordinación', 'resuelto': 'Resuelto'}


def _claves(request):
    """[usuario, período elegido]: los parámetros con que la base decide qué puede ver."""
    periodo = periodo_seleccionado(request)
    return [request.usuario_actual.id, periodo.id if periodo else None]


def _visible_o_404(request, pk):
    """Expediente de cualquier período, si el usuario puede verlo."""
    f = fila('SELECT v.* FROM fn_practicas_visibles(%s, NULL, TRUE) f JOIN v_practica_completa v ON v.id = f.id '
             'WHERE v.id = %s', [request.usuario_actual.id, pk])
    if not f:
        raise Http404
    return a_modelo(Practica, f)


# ---------------------------------------------------------------------
# Inicio
# ---------------------------------------------------------------------
def _siguiente_paso(p):
    """(texto, ruta) de lo que el estudiante debe hacer ahora."""
    if p.estado == 'asignado':
        if resumen_plan(p)[2]:
            return 'Completa la planificación de tus actividades.', 'mi_plan'
        return 'Descarga, firma y sube los anexos de inicio.', 'mis_documentos'
    return {
        'habilitado': ('Elige el lugar donde harás tus prácticas.', 'mi_lugar'),
        'preferencia': ('La tutora de prácticas revisará tu preferencia y te asignará un lugar.', 'mi_lugar'),
        'docs_inicio': ('Tus documentos están aprobados: la tutora emitirá el memo de inicio.', 'mi_expediente'),
        'memo_inicio': ('La coordinación emitirá tu resolución de inicio.', 'mi_expediente'),
        'en_practica': ('Sube un informe cada mes y, al terminar, el documento técnico y el informe final.', 'mis_documentos'),
        'cierre': ('Tus documentos finales están aprobados: la tutora emitirá el memo de culminación.', 'mi_expediente'),
        'memo_fin': ('La coordinación emitirá tu resolución final.', 'mi_expediente'),
        'finalizado': ('Cumpliste el requisito de prácticas laborales. Descarga tus resoluciones.', 'mi_expediente'),
        'ayudantia': ('La tutora revisa tu certificación de ayudantía de cátedra.', 'mis_documentos'),
        'retirado': ('Estás fuera del listado de este período. Si fue un error, comunícate con la coordinación.', 'mi_expediente'),
    }[p.estado]


def _inicio_estudiante(request):
    p = practica_estudiante(request)
    ctx = {'practica': p, 'carreras': filas('SELECT id, nombre FROM v_carrera ORDER BY nombre'), 'campos': CAMPOS_CORRECCION}
    if not p:
        return ctx
    docs = lista_documentos(p)
    texto_paso, ruta = _siguiente_paso(p)
    ctx.update(
        pasos=pasos(p), siguiente=texto_paso, siguiente_url=reverse(ruta),
        kpis=[('Estado', p.get_estado_display(), p.periodo.nombre, 'ok' if p.estado == 'finalizado' else ''),
              ('Lugar', p.lugar or 'Por asignar', str(p.tutor_laboral or ''), ''),
              ('Horas a la fecha', f'{horas_a_la_fecha(p) if p.estado not in ("retirado", "habilitado", "preferencia", "ayudantia") else 0}'
               f' / {p.horas_totales}', f'Hasta el {p.fecha_fin:%d/%m/%Y}' if p.fecha_fin else '', ''),
              ('Documentos aprobados', f'{sum(1 for d in docs if d["doc"] and d["doc"].estado == "aprobado")} / {len(docs)}', '', '')],
        pendientes=[(d['nombre'], d['doc'].observacion if d['doc'] and d['doc'].estado == 'rechazado' else 'Por subir', 1,
                     reverse('mis_documentos'))
                    for d in docs if d['puede_subir'] and (not d['doc'] or d['doc'].estado == 'rechazado')])
    return ctx


def _inicio_personal(request):
    rol, claves = request.usuario_actual.rol, _claves(request)
    cuenta = {f.estado: f.total for f in filas('SELECT * FROM fn_estados_practicas(%s, %s)', claves)}
    hay = fila('SELECT * FROM fn_pendientes_inicio(%s, %s, %s, %s)', [*claves, hoy(), POR_VENCER_DIAS])
    nombres, n = dict(Practica.ESTADOS), lambda *estados: sum(cuenta.get(e, 0) for e in estados)
    total, retirados = sum(cuenta.values()), n('retirado')
    kpis = [('Estudiantes', total - retirados, f'{retirados} retirado(s)', ''),
            ('En trámite de inicio', n('habilitado', 'preferencia', 'asignado', 'docs_inicio', 'memo_inicio'), 'Antes de la resolución', 'warn'),
            ('En prácticas', n('en_practica'), '', ''),
            ('Finalizados', n('finalizado'), 'Con resolución de fin', 'ok')]
    if rol == 'coordinador':
        pend = [
            ('Listado de habilitados', 'estudiantes sin enviar a la tutora', hay.sin_enviar, 'listado'),
            ('Resoluciones de inicio', 'estudiantes con memo de inicio', n('memo_inicio'), 'resoluciones'),
            ('Resoluciones de fin', 'estudiantes con memo o ayudantía aprobada', n('memo_fin'), 'resoluciones'),
            ('Imprevistos', 'casos elevados por la tutora', hay.imprevistos, 'imprevistos'),
            ('Solicitudes de corrección', 'pedidos sin responder', hay.solicitudes, 'coordinacion_solicitudes'),
            ('Notificaciones', 'correos que no se enviaron', hay.notificaciones, 'coordinacion_notificaciones')]
    elif rol == 'tutor_laboral':
        kpis[0] = ('Practicantes', total, 'A tu cargo en este período', '')
        pend = [('Informes por aprobar', 'documentos técnicos e informes finales', hay.documentos, 'documentos'),
                ('Imprevistos', 'reportes por confirmar', hay.imprevistos, 'imprevistos')]
    else:
        pend = [
            ('Asignar lugar', 'estudiantes que esperan asignación', n('preferencia'), 'estudiantes'),
            ('Contactar estudiantes', 'aún no eligen lugar', n('habilitado'), 'estudiantes'),
            ('Documentos', 'archivos por revisar', hay.documentos, 'documentos'),
            ('Memo de inicio', 'estudiantes con documentos aprobados', n('docs_inicio'), 'memos'),
            ('Memo de culminación', 'estudiantes que terminaron', n('cierre'), 'memos'),
            ('Informes mensuales', 'estudiantes atrasados', hay.atrasados, 'seguimiento'),
            ('Visitas', 'estudiantes sin visita en el último mes', hay.sin_visita, 'seguimiento'),
            ('Imprevistos', 'casos por elevar a coordinación', hay.imprevistos, 'imprevistos'),
            ('Convenios', 'convenios por vencer', hay.convenios, 'convenios')]
    return {'kpis': kpis, 'pendientes': [(a, b, c, reverse(d)) for a, b, c, d in pend if c],
            'barras': [{'label': nombres[e], 'value': cuenta.get(e, 0), 'max': total or 1,
                        'color': '#b94a48' if e == 'retirado' else '#1a7504'} for e, _ in Practica.ESTADOS if cuenta.get(e)]}


@requiere_rol(*ROLES_PROCESO)
def inicio(request):
    estudiante = request.usuario_actual.rol == 'estudiante'
    if request.method == 'POST':
        return procesar(request, {'solicitar_correccion': crear_solicitud} if estudiante else {})
    return render(request, 'inicio.html', _inicio_estudiante(request) if estudiante else _inicio_personal(request))


# ---------------------------------------------------------------------
# Expediente
# ---------------------------------------------------------------------
def _devolver(request):
    """La coordinación devuelve un documento antes de emitir la resolución."""
    if request.usuario_actual.rol != 'coordinador':
        raise Aviso('Solo la coordinación puede devolver documentos ya aprobados.')
    p = practica_de(request, request.POST.get('practica_id'), 'memo_inicio', 'memo_fin')
    d = next((d for d in documentos_actuales(p).values() if d.id == entero(request.POST.get('documento_id'))), None)
    if not d or d.estado != 'aprobado' or (p.estado == 'memo_fin' and d.tipo in DOCS_INICIO):
        raise Aviso('El documento seleccionado no se puede devolver.')
    rechazar_documento(p, d, texto(request, 'observacion', 'Qué debe corregir', 5), request.usuario_actual)
    p.estado = valor('CALL sp_devolver_practica(%s, NULL)', [p.id])
    registrar_bitacora(request.usuario_actual.id, 'RECHAZAR', 'documento', d.id, f'{nombre_documento(d.tipo, d.numero)} de {p}')
    return f'Documento devuelto. {p} regresó a: {p.get_estado_display()}.'


ACCIONES_EXPEDIENTE = {'devolver': _devolver, 'retirar': ACCIONES_PRACTICA['retirar'], 'reactivar': ACCIONES_PRACTICA['reactivar']}


def _pagina_expediente(request, p):
    rol, periodo = request.usuario_actual.rol, periodo_seleccionado(request)
    editable = p.periodo_id == getattr(periodo, 'id', None) and not es_solo_lectura(periodo)
    docs = lista_documentos(p)
    if p.estado == 'memo_inicio':
        devolvibles = [d for d in docs if d['etapa'] == 'Inicio']
    elif p.estado == 'memo_fin':
        devolvibles = [d for d in docs if d['etapa'] != 'Inicio']
    else:
        devolvibles = []
    dias, total, _ = resumen_plan(p)
    return render(request, 'expediente.html', {
        'p': p, 'pasos': [] if p.estado == 'retirado' else pasos(p), 'documentos': docs, 'dias': dias, 'total_plan': total,
        'resoluciones': filas('SELECT * FROM v_resolucion WHERE practica_id = %s ORDER BY fecha, id', [p.id]),
        'visitas': [a_modelo(Visita, f) for f in
                    filas('SELECT * FROM v_visita WHERE practica_id = %s ORDER BY fecha DESC, id DESC', [p.id])],
        'imprevistos': filas('SELECT * FROM v_imprevisto WHERE practica_id = %s ORDER BY fecha DESC, id DESC', [p.id]),
        'es_coordinador': rol == 'coordinador',
        'devolvibles': devolvibles if editable and rol == 'coordinador' else [],
        'puede_retirar': editable and rol in ('coordinador', *TUTORIA) and p.estado not in ('retirado', 'finalizado'),
        'puede_reactivar': editable and rol == 'coordinador' and p.estado == 'retirado',
    })


@requiere_rol('coordinador', 'tutor_laboral', *TUTORIA)
def expediente(request, pk):
    if request.method == 'POST':
        return procesar(request, ACCIONES_EXPEDIENTE)
    return _pagina_expediente(request, _visible_o_404(request, pk))


@requiere_rol('estudiante')
def mi_expediente(request):
    p = practica_estudiante(request)
    return _pagina_expediente(request, p) if p else render(request, 'estudiante/sin_expediente.html')


# ---------------------------------------------------------------------
# Matriz de prácticas (se genera con los datos ya registrados)
# ---------------------------------------------------------------------
def _filas_matriz(request):
    practicas = []
    for f in filas('SELECT v.*, m.siglas, m.res_inicio_id, m.res_inicio_numero, m.res_fin_id, m.res_fin_numero '
                   'FROM fn_practicas_visibles(%s, %s) f JOIN v_matriz_practica m ON m.practica_id = f.id '
                   'JOIN v_practica_completa v ON v.id = f.id ORDER BY v.apellidos, v.nombres, v.id', _claves(request)):
        p = a_modelo(Practica, f)
        p.siglas = f.siglas
        p.res_inicio = Resolucion(id=f.res_inicio_id, numero=f.res_inicio_numero) if f.res_inicio_id else None
        p.res_fin = Resolucion(id=f.res_fin_id, numero=f.res_fin_numero) if f.res_fin_id else None
        practicas.append(p)
    return practicas


@requiere_rol('coordinador', *TUTORIA)
def matriz(request):
    return render(request, 'matriz.html', {'practicas': _filas_matriz(request)})


def _celda(valor):
    """Texto seguro para Excel: no se interpreta como fórmula."""
    valor = '' if valor is None else str(valor)
    return "'" + valor if valor[:1] in ('=', '+', '-', '@') else valor


@requiere_rol('coordinador', *TUTORIA)
def matriz_exportar(request):
    periodo = periodo_seleccionado(request)
    r = HttpResponse('\ufeff', content_type='text/csv; charset=utf-8')
    r['Content-Disposition'] = f'attachment; filename="matriz_practicas_{periodo.id if periodo else 0}.csv"'
    w = csv.writer(r, delimiter=';')
    w.writerow(['Período académico', 'Siglas', 'Carrera', 'N.º resolución de inicio', 'N.º resolución de fin', 'Estudiante',
                'Cédula', 'Semestre', 'Empresa', 'Dirección', 'Fecha de inicio', 'Fecha de fin', 'Total de horas',
                'Tutor laboral', 'Memo de inicio', 'Fecha del memo de inicio', 'Memo de fin', 'Fecha del memo de fin', 'Estado'])
    f = lambda d: f'{d:%d/%m/%Y}' if d else ''  # noqa: E731
    for p in _filas_matriz(request):
        w.writerow([_celda(x) for x in (
            p.periodo.nombre, p.siglas, p.carrera.nombre, p.res_inicio.numero if p.res_inicio else '',
            p.res_fin.numero if p.res_fin else '', p, p.cedula, p.semestre, p.lugar, p.empresa.direccion if p.empresa_id else '',
            f(p.fecha_inicio), f(p.fecha_fin), p.horas_totales, p.tutor_laboral or '',
            p.memo_inicio.numero if p.memo_inicio_id else '', f(p.memo_inicio.fecha) if p.memo_inicio_id else '',
            p.memo_fin.numero if p.memo_fin_id else '', f(p.memo_fin.fecha) if p.memo_fin_id else '', p.get_estado_display())])
    return r


# ---------------------------------------------------------------------
# Imprevistos: estudiante -> tutor laboral -> tutora -> coordinación
# ---------------------------------------------------------------------
def _imprevisto(request, *estados):
    consulta = 'SELECT * FROM v_imprevisto WHERE id = %s'
    pk = entero(request.POST.get('imprevisto_id'), 0)
    i = fila(consulta, [pk])
    if not i:
        raise Aviso('El imprevisto seleccionado no existe.')
    p = practica_de(request, i.practica_id, 'en_practica')
    i = fila(consulta, [pk])  # se relee con el expediente ya bloqueado
    if i.estado not in estados:
        raise Aviso('El imprevisto ya pasó a la siguiente etapa.')
    return i, p


def _exige(request, *roles):
    if request.usuario_actual.rol not in roles:
        raise Aviso('Esta acción no corresponde a tu rol.')


def _horas(request, p):
    horas = entero(request.POST.get('horas_cumplidas'), -1)
    if not 0 <= horas <= p.horas_totales:
        raise Aviso(f'Las horas cumplidas deben estar entre 0 y {p.horas_totales}.')
    return horas


def _reportar(request):
    _exige(request, 'estudiante')
    p = practica_estudiante(request)
    if not p:
        raise Aviso('No tienes un expediente en este período.')
    p = practica_de(request, p.id, 'en_practica')
    if valor('SELECT count(*) FROM v_imprevisto WHERE practica_id = %s AND estado <> %s', [p.id, 'resuelto']):
        raise Aviso('Ya tienes un imprevisto en trámite.')
    fecha = parse_fecha(request.POST.get('fecha'))
    if not fecha or not p.fecha_inicio <= fecha <= hoy():
        raise Aviso('La fecha debe estar entre el inicio de tus prácticas y hoy.')
    descripcion = texto(request, 'descripcion', 'Qué ocurrió', 10)
    nuevo = valor('CALL sp_reportar_imprevisto(%s, %s, %s, NULL)', [p.id, fecha, descripcion])
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'imprevisto', nuevo, f'Imprevisto de {p}')
    avisar(p.tutor_laboral, 'Imprevisto reportado', f'Imprevisto de {p}',
           f'{p} reportó un imprevisto: {descripcion} Confírmalo en el sistema.', p.periodo_id)
    return 'Imprevisto reportado a tu tutor laboral.'


def _confirmar(request):
    _exige(request, 'tutor_laboral')
    i, p = _imprevisto(request, 'reportado')
    valor('CALL sp_tramitar_imprevisto(%s, %s, %s, %s)',
          [i.id, 'confirmado', _horas(request, p), texto(request, 'nota', 'Observación', 5)])
    registrar_bitacora(request.usuario_actual.id, 'CONFIRMAR', 'imprevisto', i.id, f'Imprevisto de {p}')
    avisar(p.asignado_por, 'Imprevisto confirmado', f'Imprevisto de {p}',
           f'el tutor laboral confirmó el imprevisto de {p}. Revísalo y elévalo a coordinación.', p.periodo_id)
    return f'Imprevisto de {p} enviado a la tutora de prácticas.'


def _elevar(request):
    _exige(request, *TUTORIA)
    i, p = _imprevisto(request, 'reportado', 'confirmado')  # la tutora puede avanzar si el tutor laboral no responde
    valor('CALL sp_tramitar_imprevisto(%s, %s, %s, %s)',
          [i.id, 'elevado', _horas(request, p), texto(request, 'nota', 'Observación', 5)])
    registrar_bitacora(request.usuario_actual.id, 'ELEVAR', 'imprevisto', i.id, f'Imprevisto de {p}')
    for c in filas('SELECT id, nombres, correo FROM v_coordinador_activo ORDER BY id'):
        avisar(c, 'Imprevisto por resolver', f'Imprevisto de {p}', f'el imprevisto de {p} espera tu resolución.', p.periodo_id)
    return f'Imprevisto de {p} elevado a coordinación.'


def _resolver(request):
    _exige(request, 'coordinador')
    i, p = _imprevisto(request, 'elevado')
    resultado, nota = request.POST.get('resultado'), texto(request, 'nota', 'Resolución', 5)
    if resultado not in ('continua', 'reconoce', 'retiro'):
        raise Aviso('Selecciona cómo se resuelve el imprevisto.')
    horas = vuelve = None
    if resultado == 'reconoce':
        horas, vuelve = _horas(request, p), parse_fecha(request.POST.get('reanudacion'))
        if horas >= p.horas_totales:
            raise Aviso('Si ya completó todas las horas elige "Continúa sin cambios".')
        if not vuelve or vuelve < i.fecha or vuelve > p.periodo.fecha_fin:
            raise Aviso(f'La fecha en que retoma debe estar entre el {i.fecha:%d/%m/%Y} y el {p.periodo.fecha_fin:%d/%m/%Y}.')
        p.horas_reconocidas, p.reanudacion = horas, vuelve
    p.fecha_fin = valor('CALL sp_resolver_imprevisto(%s, %s, %s, %s, %s, NULL)', [i.id, resultado, nota, horas, vuelve])
    registrar_bitacora(request.usuario_actual.id, 'RESOLVER', 'imprevisto', i.id, f'Imprevisto de {p}: {resultado}')
    if resultado == 'retiro':
        retirar(p, nota)
        return f'Imprevisto resuelto: {p} fue retirado.'
    avanzar(p)
    detalle = (f'se te reconocen {p.horas_reconocidas} horas y retomas desde el {p.reanudacion:%d/%m/%Y}; describe las nuevas '
               'actividades en tu planificación.' if resultado == 'reconoce' else 'continúas tus prácticas sin cambios.')
    avisar(p.estudiante, 'Imprevisto resuelto', 'Se resolvió tu imprevisto', detalle, p.periodo_id)
    return f'Imprevisto de {p} resuelto.'


@requiere_rol(*ROLES_PROCESO)
def imprevistos(request):
    if request.method == 'POST':
        return procesar(request, {'reportar': _reportar, 'confirmar': _confirmar, 'elevar': _elevar, 'resolver': _resolver})
    rol = request.usuario_actual.rol
    mios = {'tutor_laboral': ('reportado',), 'coordinador': ('elevado',)}.get(rol, ('reportado', 'confirmado') if rol in TUTORIA else ())
    lista = [a_modelo(Imprevisto, f) for f in
             filas('SELECT v.* FROM fn_practicas_visibles(%s, %s) f JOIN v_imprevisto v ON v.practica_id = f.id '
                   'ORDER BY v.creado_en DESC, v.id DESC', _claves(request))]
    for i in lista:
        i.estado_nombre = ORDEN_IMPREVISTO[i.estado]
        i.turno = i.estado in mios and i.practica.estado == 'en_practica'
        i.horas = i.horas_cumplidas if i.horas_cumplidas is not None else ''
    p = practica_estudiante(request) if rol == 'estudiante' else None
    return render(request, 'imprevistos.html', {
        'imprevistos': lista, 'estados': ORDEN_IMPREVISTO.items(), 'hoy': hoy(),
        'puede_reportar': bool(p) and p.estado == 'en_practica' and all(i.estado == 'resuelto' for i in lista),
        'accion': {'tutor_laboral': 'confirmar', 'coordinador': 'resolver'}.get(rol, 'elevar')})


# ---------------------------------------------------------------------
# Descargas (siempre comprueban que el expediente sea visible para el usuario)
# ---------------------------------------------------------------------
def _pdf(datos, nombre):
    r = HttpResponse(bytes(datos), content_type='application/pdf')
    r.headers['Content-Disposition'] = f'inline; filename="{nombre}"'
    return r


@requiere_rol(*ROLES_PROCESO)
def documento_descargar(request, pk):
    d = fila('SELECT * FROM fn_documento_descarga(%s, %s)', [request.usuario_actual.id, pk]) if pk <= MAX_ENTERO else None
    if not d:
        raise Http404
    return _pdf(d.contenido, f'{d.tipo}_{d.numero}_{d.cedula}.pdf')


@requiere_rol('estudiante', 'coordinador', *TUTORIA)
def anexo_descargar(request, pk, tipo):
    p = _visible_o_404(request, pk)
    if tipo not in DOCS_INICIO or not p.empresa_id or not p.fecha_inicio:
        raise Http404
    return _pdf(anexo(p, tipo), f'{tipo}_{p.cedula}.pdf')


@requiere_rol('coordinador', *TUTORIA)
def memo_descargar(request, pk):
    m = fila('SELECT * FROM v_memo WHERE id = %s', [pk])
    if not m:
        raise Http404
    practicas = filas('SELECT * FROM v_practica_completa WHERE CASE WHEN %s THEN memo_fin_id ELSE memo_inicio_id END = %s '
                      'ORDER BY apellidos, nombres, id', [m.tipo == 'fin', pk])
    return _pdf(memo_pdf(a_modelo(Memo, m), [a_modelo(Practica, p) for p in practicas]), f'memo_{m.id}.pdf')


@requiere_rol(*ROLES_PROCESO)
def resolucion_descargar(request, pk):
    f = fila('SELECT * FROM v_resolucion WHERE id = %s', [pk])
    if not f:
        raise Http404
    r = a_modelo(Resolucion, f)
    r.practica = _visible_o_404(request, r.practica_id)
    return _pdf(resolucion_pdf(r), f'resolucion_{r.tipo}_{r.practica.cedula}.pdf')


@requiere_rol(*ROLES_PROCESO)
def formato_descargar(request, tipo):
    f = fila('SELECT * FROM fn_formato_archivo(%s)', [tipo])
    if not f:
        raise Http404
    extension = f.nombre_archivo.rsplit('.', 1)[-1].lower()
    r = HttpResponse(bytes(f.contenido), content_type=mimetypes.guess_type(f'x.{extension}')[0] or 'application/octet-stream')
    r['Content-Disposition'] = f'attachment; filename="formato_{tipo}.{extension}"'
    return r
