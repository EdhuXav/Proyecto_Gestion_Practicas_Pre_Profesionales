"""Módulos del Coordinador de Carrera: habilitados, resoluciones, formatos, solicitudes y notificaciones.

No usa el ORM: lee con vistas y funciones y escribe con procedimientos (sql/programables/15_coordinacion.sql
y los anteriores). Los modelos solo sirven de contenedor: a_modelo los carga sin consultar la base."""
import csv
import io
import json

from django.db import transaction
from django.shortcuts import render
from django.utils import timezone

from .auth import registrar_bitacora, requiere_rol
from .bd import a_modelo, fila, filas, valor
from .flujo import (
    DOCUMENTOS, MAX_PDF, Aviso, avisar, practica_de, practicas_visibles, procesar, requisito, texto,
)
from .models import Formato, Notificacion, Practica, RequisitoCarrera, Resolucion, SolicitudCorreccion
from .utils import entero, es_solo_lectura, hoy, msg_bd, notificar, parse_fecha, periodo_seleccionado, reenviar

COLUMNAS = ('cedula', 'apellidos', 'nombres', 'correo', 'semestre', 'condicion')


def _periodo_id(request):
    periodo = periodo_seleccionado(request)
    return periodo.id if periodo else None


# ---------------------------------------------------------------------
# Estudiantes habilitados (reporte de matriculados del SGA)
# ---------------------------------------------------------------------
def _sin_tildes(t):
    return (t or '').strip().lower().translate(str.maketrans('áéíóúü', 'aeiouu'))


def _habilitar(request, carrera, req, periodo, estudiantes):
    """Crea los expedientes válidos. Devuelve ([(id, nombre)], errores)."""
    revision = {f.cedula: f for f in filas('SELECT * FROM fn_verificar_cedulas(%s, %s::TEXT[])',
                                           [periodo.id, [f['cedula'] for f in estudiantes]])}
    ya = {c for c, f in revision.items() if f.en_listado}
    nuevos, errores = [], []
    for f in estudiantes:
        quien, semestre, condicion = f'{f["apellidos"]} {f["nombres"]}'.strip() or f['cedula'], entero(f['semestre'], 0), None
        for c in ('aprobada', 'matriculado'):
            if _sin_tildes(f['condicion'])[:7] == c[:7]:
                condicion = c
        if not revision[f['cedula']].valida:
            errores.append(f'{quien}: cédula no válida')
        elif not f['apellidos'] or not f['nombres']:
            errores.append(f'{f["cedula"]}: faltan apellidos o nombres')
        elif f['correo'] and '@' not in f['correo']:
            errores.append(f'{quien}: correo no válido')
        elif not req.semestre_minimo <= semestre <= 12:
            errores.append(f'{quien}: debe estar al menos en semestre {req.semestre_minimo}')
        elif not condicion:
            errores.append(f'{quien}: no consta como aprobado ni matriculado en {req.asignatura}')
        elif f['cedula'] in ya:
            errores.append(f'{quien}: ya está en el listado')
        elif revision[f['cedula']].cumplida:
            errores.append(f'{quien}: ya cumplió sus prácticas en otro período')
        else:
            ya.add(f['cedula'])
            nuevos.append({
                'cedula': f['cedula'], 'apellidos': f['apellidos'][:80].title(), 'nombres': f['nombres'][:80].title(),
                'correo': f['correo'][:120].lower() or None, 'semestre': semestre, 'condicion': condicion})
    if not nuevos:
        return [], errores
    ids = valor('CALL sp_habilitar_practicas(%s, %s, %s, %s, %s, NULL)',
                [periodo.id, carrera.id, request.usuario_actual.id, req.horas_totales, json.dumps(nuevos)])
    return [(i, f'{n["apellidos"]} {n["nombres"]}'.strip()) for i, n in zip(ids, nuevos)], errores


def _contexto_listado(request):
    periodo = periodo_seleccionado(request)
    carrera = fila('SELECT * FROM v_carrera WHERE id = %s', [entero(request.POST.get('carrera_id'), 0)])
    if not periodo:
        raise Aviso('Crea primero un período académico.')
    if not carrera:
        raise Aviso('Selecciona la carrera.')
    return carrera, requisito(carrera.id), periodo


def _agregar(request):
    datos = {c: (request.POST.get(c) or '').strip() for c in COLUMNAS}
    nuevos, errores = _habilitar(request, *_contexto_listado(request), [datos])
    if errores:
        raise Aviso(errores[0] + '.')
    practica_id, nombre = nuevos[0]
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'practica', practica_id, f'Habilitado: {nombre}')
    return f'{nombre} agregado al listado.'


def _leer_csv(archivo):
    """Filas del reporte en CSV (separado por ; , o tabulación), con o sin encabezado."""
    if not archivo:
        raise Aviso('Selecciona el archivo CSV.')
    if archivo.size > MAX_PDF:
        raise Aviso('El archivo supera el tamaño máximo de 5 MB.')
    datos = archivo.read()
    if b'\x00' in datos:
        raise Aviso('El archivo no es un CSV. En Excel usa "Guardar como" y elige CSV.')
    try:
        contenido = datos.decode('utf-8-sig')
    except UnicodeDecodeError:
        contenido = datos.decode('cp1252', 'replace')
    primera = contenido.split('\n', 1)[0]
    lineas = [[c.strip() for c in f] for f in csv.reader(io.StringIO(contenido), delimiter=max(';,\t', key=primera.count))]
    lineas = [f for f in lineas if any(f)]
    if not lineas:
        raise Aviso('El archivo está vacío.')
    orden = list(COLUMNAS)
    if not lineas[0][0].replace(' ', '').isdigit():
        cabecera = [_sin_tildes(c) for c in lineas.pop(0)]
        orden = [next((c for c in COLUMNAS if h.startswith(c)), None) for h in cabecera]
        faltan = [c for c in COLUMNAS if c not in orden and c != 'correo']
        if faltan:
            raise Aviso(f'Al archivo le faltan estas columnas: {", ".join(faltan)}.')
    salida = []
    for f in lineas[:2000]:
        datos = dict.fromkeys(COLUMNAS, '')
        datos.update({c: v for c, v in zip(orden, f) if c})
        if datos['cedula'].isdigit():
            datos['cedula'] = datos['cedula'].zfill(10)  # Excel quita el cero inicial
        salida.append(datos)
    return salida


def _importar(request):
    nuevos, errores = _habilitar(request, *_contexto_listado(request), _leer_csv(request.FILES.get('archivo')))
    detalle = ''
    if errores:
        detalle = f' No se agregaron {len(errores)}: ' + '; '.join(errores[:5]) + ('…' if len(errores) > 5 else '.')
    if not nuevos:
        raise Aviso('Ningún estudiante fue agregado.' + detalle)
    registrar_bitacora(request.usuario_actual.id, 'IMPORTAR', 'practica', None, f'Listado del SGA: {len(nuevos)} habilitado(s)')
    return f'{len(nuevos)} estudiante(s) agregado(s) al listado.' + detalle


def _quitar(request):
    p = practica_de(request, request.POST.get('practica_id'), 'habilitado')
    valor('CALL sp_quitar_practica(%s)', [p.id])
    registrar_bitacora(request.usuario_actual.id, 'ELIMINAR', 'practica', p.id, f'Quitado del listado: {p} ({p.cedula})')
    return f'{p} fue quitado del listado.'


def _enviar_listado(request):
    periodo = periodo_seleccionado(request)
    nuevos = [a_modelo(Practica, f) for f in
              filas('SELECT * FROM v_practica_completa WHERE periodo_id = %s AND enviado_en IS NULL ORDER BY id',
                    [periodo.id if periodo else None])]
    if not nuevos:
        raise Aviso('No hay estudiantes nuevos por enviar.')
    tutores = filas('SELECT * FROM fn_destinatarios_listado() ORDER BY id')
    if not tutores:
        raise Aviso('Aún no hay una cuenta de Tutor Académico. Pide al administrador que la cree.')
    valor('CALL sp_enviar_listado(%s)', [[p.id for p in nuevos]])
    registrar_bitacora(request.usuario_actual.id, 'ENVIAR', 'practica', None, f'Listado enviado: {len(nuevos)} estudiante(s)')
    for t in tutores:
        avisar(t, 'Listado de habilitados', f'Estudiantes habilitados {periodo.nombre}',
               f'recibiste {len(nuevos)} estudiante(s) habilitado(s) para prácticas.', periodo.id)
    for p in nuevos:
        avisar(p.estudiante, 'Habilitado para prácticas', 'Puedes iniciar tus prácticas laborales',
               f'estás en el listado de prácticas del período {periodo.nombre}. Ingresa al sistema y elige tu lugar.', periodo.id)
    return f'Listado enviado: {len(nuevos)} estudiante(s).'


@requiere_rol('coordinador')
def listado(request):
    if request.method == 'POST':
        return procesar(request, {'agregar': _agregar, 'importar': _importar, 'quitar': _quitar, 'enviar': _enviar_listado})
    lista = practicas_visibles(request)
    requisitos = {r.carrera_id: r for r in filas('SELECT * FROM v_requisito_carrera')}
    carreras = filas('SELECT * FROM v_carrera ORDER BY nombre, id')
    for c in carreras:
        c.req = requisitos.get(c.id) or RequisitoCarrera(carrera_id=c.id)
    return render(request, 'coordinacion/listado.html', {
        'practicas': lista, 'carreras': carreras, 'por_enviar': sum(1 for p in lista if not p.enviado_en)})


# ---------------------------------------------------------------------
# Resoluciones individuales
# ---------------------------------------------------------------------
def _emitir(request):
    p = practica_de(request, request.POST.get('practica_id'), 'memo_inicio', 'memo_fin')
    numero, fecha = texto(request, 'numero', 'Número de resolución', maximo=60), parse_fecha(request.POST.get('fecha'))
    if not fecha or fecha > hoy():
        raise Aviso('La fecha de la resolución es obligatoria y no puede ser futura.')
    if valor('SELECT count(*) FROM v_resolucion WHERE lower(numero) = lower(%s)', [numero]):
        raise Aviso('Ya existe una resolución con ese número.')
    r = fila('CALL sp_emitir_resolucion(%s, %s, %s, %s, NULL, NULL, NULL)', [p.id, numero, fecha, request.usuario_actual.id])
    tipo, p.estado = r.p_tipo, r.p_estado
    registrar_bitacora(request.usuario_actual.id, 'EMITIR', 'resolucion', r.p_id, f'Resolución de {tipo} {numero}: {p}')
    if tipo == 'inicio':
        avisar(p.estudiante, 'Resolución de inicio', 'Tu resolución de inicio fue emitida',
               f'se emitió la resolución {numero}: estás autorizado a realizar tus prácticas en {p.lugar}.', p.periodo_id)
        avisar(p.tutor_laboral, 'Resolución de inicio', f'{p} inicia sus prácticas',
               f'{p} está autorizado a realizar sus prácticas desde el {p.fecha_inicio:%d/%m/%Y}.', p.periodo_id)
    else:
        avisar(p.estudiante, 'Resolución de fin', 'Cumpliste tus prácticas laborales',
               f'se emitió la resolución {numero} que aprueba tus {p.horas_totales} horas de prácticas.', p.periodo_id)
    return f'Resolución {numero} emitida. {p}: {p.get_estado_display().lower()}.'


@requiere_rol('coordinador')
def resoluciones(request):
    if request.method == 'POST':
        return procesar(request, {'emitir': _emitir})
    emitidas = [
        Resolucion(id=f.resolucion_id, tipo=f.tipo, numero=f.numero, fecha=f.fecha, practica=a_modelo(Practica, f))
        for f in filas('SELECT v.*, r.id AS resolucion_id, r.tipo, r.numero, r.fecha FROM fn_practicas_visibles(%s, %s) f '
                       'JOIN v_practica_completa v ON v.id = f.id JOIN v_resolucion r ON r.practica_id = v.id '
                       'ORDER BY r.fecha DESC, r.id DESC', [request.usuario_actual.id, _periodo_id(request)])]
    return render(request, 'coordinacion/resoluciones.html', {
        'pendientes': practicas_visibles(request, 'memo_inicio', 'memo_fin'), 'emitidas': emitidas, 'hoy': hoy()})


# ---------------------------------------------------------------------
# Formatos oficiales y feriados
# ---------------------------------------------------------------------
def _subir_formato(request):
    tipo, archivo = request.POST.get('tipo'), request.FILES.get('archivo')
    if tipo not in DOCUMENTOS or not archivo:
        raise Aviso('Selecciona el formato y el archivo.')
    if archivo.size > MAX_PDF:
        raise Aviso('El archivo supera el tamaño máximo de 5 MB.')
    datos, extension = archivo.read(), archivo.name.rsplit('.', 1)[-1].lower()
    firma = {'pdf': b'%PDF', 'docx': b'PK', 'doc': b'\xd0\xcf'}.get(extension)
    if not firma or not datos.startswith(firma):
        raise Aviso('El formato debe ser un archivo PDF o Word.')
    valor('CALL sp_guardar_formato(%s, %s, %s, %s)', [tipo, archivo.name[-200:], datos, request.usuario_actual.id])
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'formato', None, DOCUMENTOS[tipo])
    return f'Formato actualizado: {DOCUMENTOS[tipo]}.'


def _quitar_formato(request):
    tipo = request.POST.get('tipo')
    valor('CALL sp_quitar_formato(%s)', [tipo])
    registrar_bitacora(request.usuario_actual.id, 'ELIMINAR', 'formato', None, DOCUMENTOS.get(tipo))
    return 'Formato quitado.'


def _agregar_feriado(request):
    fecha = parse_fecha(request.POST.get('fecha'))
    if not fecha:
        raise Aviso('La fecha del feriado es obligatoria.')
    nombre = texto(request, 'nombre', 'Nombre', 3, 80)
    afectados = valor('CALL sp_guardar_feriado(%s, %s, NULL)', [fecha, nombre])
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'feriado', None, f'{fecha}: {nombre}')
    return f'Feriado {nombre} guardado.' + (
        f' {afectados} planificación(es) tienen ese día y deben recalcularse.' if afectados else '')


def _quitar_feriado(request):
    valor('CALL sp_quitar_feriado(%s)', [parse_fecha(request.POST.get('fecha'))])
    registrar_bitacora(request.usuario_actual.id, 'ELIMINAR', 'feriado', None, request.POST['fecha'])
    return 'Feriado quitado.'


@requiere_rol('coordinador')
def formatos(request):
    if request.method == 'POST':
        return procesar(request, {'subir': _subir_formato, 'quitar': _quitar_formato,
                                  'feriado': _agregar_feriado, 'quitar_feriado': _quitar_feriado})
    cargados = {f.tipo: a_modelo(Formato, f) for f in filas('SELECT * FROM v_formato_cargado')}
    return render(request, 'coordinacion/formatos.html', {
        'formatos': [(t, n, cargados.get(t)) for t, n in DOCUMENTOS.items()],
        'feriados': filas('SELECT * FROM v_feriado ORDER BY fecha')})


# ---------------------------------------------------------------------
# Solicitudes de corrección
# ---------------------------------------------------------------------
def _solicitud(pk):
    f = fila('SELECT * FROM v_solicitud_correccion WHERE id = %s', [pk])
    return a_modelo(SolicitudCorreccion, f) if f else None


@requiere_rol('coordinador')
def coordinacion_solicitudes(request):
    error = success = None
    if request.method == 'POST':
        action = (request.POST.get('action') or '').strip()
        sol = _solicitud(entero(request.POST.get('solicitud_id'), 0))
        motivo = (request.POST.get('motivo') or '').strip()
        if not sol:
            error = 'La solicitud seleccionada no existe.'
        elif action == 'rechazar' and len(motivo) < 5:
            error = 'Escribe el motivo del rechazo (mínimo 5 caracteres).'
        elif action not in ('aprobar', 'rechazar'):
            error = 'Acción no válida.'
        else:
            try:
                with transaction.atomic():
                    valor('CALL sp_resolver_solicitud(%s, %s, %s, %s)', [
                        sol.id, 'aprobada' if action == 'aprobar' else 'rechazada', request.usuario_actual.id,
                        motivo if action == 'rechazar' else None])
                    registrar_bitacora(request.usuario_actual.id, 'APROBAR' if action == 'aprobar' else 'RECHAZAR',
                                       'solicitud_correccion', sol.id, f'Corrección de {sol.campo} de {sol.estudiante}')
                est = _solicitud(sol.id).estudiante  # con el dato ya corregido
                notificar(est, 'Resultado de solicitud de corrección', 'Resultado de tu solicitud de corrección',
                          f'Hola {est.nombres}, tu solicitud de corrección de "{sol.campo}" fue '
                          f'{"aprobada" if action == "aprobar" else "rechazada. Motivo: " + motivo}.')
                success = 'Solicitud aprobada; los datos del estudiante fueron actualizados.' if action == 'aprobar' \
                    else 'Solicitud rechazada.'
            except Exception as exc:
                error = msg_bd(exc, 'No se pudo resolver la solicitud.')

    solo_lectura = es_solo_lectura(periodo_seleccionado(request))
    filtro = request.GET.get('estado') or ('todas' if solo_lectura else 'pendiente')
    if filtro not in ('pendiente', 'aprobada', 'rechazada', 'todas'):
        filtro = 'pendiente'
    todas = []
    for f in filas('SELECT v.* FROM fn_solicitudes_periodo(%s, %s) f JOIN v_solicitud_correccion v ON v.id = f.id '
                   'ORDER BY v.creada_en DESC, v.id DESC', [_periodo_id(request), solo_lectura]):
        s = a_modelo(SolicitudCorreccion, f)
        s.dato = {'cedula': 'Cédula', 'nombres': 'Nombres', 'apellidos': 'Apellidos', 'carrera': 'Carrera'}.get(s.campo, s.campo)
        s.nuevo_txt = f.valor_nuevo_texto
        todas.append(s)
    pendientes = sum(1 for s in todas if s.estado == 'pendiente')
    lista = [s for s in todas if filtro == 'todas' or s.estado == filtro]
    return render(request, 'coordinacion/solicitudes.html', {
        'solicitudes': lista, 'filtro': filtro, 'pendientes': pendientes, 'error': error, 'success': success,
    })


# ---------------------------------------------------------------------
# Notificaciones
# ---------------------------------------------------------------------
@requiere_rol('coordinador')
def coordinacion_notificaciones(request):
    error = success = None
    periodo_id = _periodo_id(request)
    if request.method == 'POST' and (request.POST.get('action') or '') == 'reenviar':
        n = fila('SELECT v.* FROM fn_notificaciones_periodo(%s) f JOIN v_notificacion v ON v.id = f.id WHERE v.id = %s',
                 [periodo_id, entero(request.POST.get('notificacion_id'), 0)])
        if not n:
            error = 'La notificación seleccionada no existe.'
        else:
            n = reenviar(n)
            if n.estado == 'enviado':
                success = f'Correo reenviado a {n.correo}.'
            else:
                error = f'El reenvío falló: {n.error}'
    notifs = [a_modelo(Notificacion, f) for f in
              filas('SELECT v.* FROM fn_notificaciones_periodo(%s) f JOIN v_notificacion v ON v.id = f.id '
                    'ORDER BY v.creada_en DESC, v.id DESC LIMIT 300', [periodo_id])]
    for n in notifs:
        n.local = timezone.localtime(n.creada_en)
    eventos = sorted({n.evento for n in notifs})
    return render(request, 'coordinacion/notificaciones.html', {
        'notificaciones': notifs, 'eventos': eventos,
        'limite': 3, 'error': error, 'success': success,
    })
