"""Módulos del Coordinador de Carrera: habilitados, resoluciones, formatos, solicitudes y notificaciones."""
import csv
import io

from django.db import connection, transaction
from django.db.models import Q
from django.shortcuts import render
from django.utils import timezone

from .auth import registrar_bitacora, requiere_rol
from .flujo import DOCUMENTOS, MAX_PDF, Aviso, avisar, practica_de, procesar, requisito, texto, visibles
from .models import (
    ActividadPlan, Carrera, Feriado, Formato, Notificacion, Practica, Resolucion, SolicitudCorreccion, Usuario,
)
from .utils import (
    entero, es_solo_lectura, filtro_fechas_periodo, hoy, msg_bd, notificar, parse_fecha, periodo_seleccionado, reenviar,
)

COLUMNAS = ('cedula', 'apellidos', 'nombres', 'correo', 'semestre', 'condicion')


def solicitudes_periodo(request):
    """Solicitudes del período elegido; las pendientes se ven en todo período editable."""
    periodo = periodo_seleccionado(request)
    filtro = filtro_fechas_periodo(request, periodo, 'creada_en')
    if not es_solo_lectura(periodo):
        filtro |= Q(estado='pendiente')
    return SolicitudCorreccion.objects.filter(filtro)


def notificaciones_periodo(request):
    """Notificaciones del período elegido (las que no guardan período se ubican por su fecha)."""
    periodo = periodo_seleccionado(request)
    if not periodo:
        return Notificacion.objects.all()
    return Notificacion.objects.filter(
        Q(periodo=periodo) | (Q(periodo__isnull=True) & filtro_fechas_periodo(request, periodo, 'creada_en')))


# ---------------------------------------------------------------------
# Estudiantes habilitados (reporte de matriculados del SGA)
# ---------------------------------------------------------------------
def _sin_tildes(t):
    return (t or '').strip().lower().translate(str.maketrans('áéíóúü', 'aeiouu'))


def _habilitar(request, carrera, req, periodo, filas):
    """Crea los expedientes válidos. Devuelve (creados, errores)."""
    cedulas = [f['cedula'] for f in filas]
    with connection.cursor() as cur:
        cur.execute("SELECT c FROM unnest(%s::text[]) AS c WHERE c !~ '^[0-9]{10}$' OR NOT fn_validar_cedula(c)", [cedulas])
        invalidas = {r[0] for r in cur.fetchall()}
    ya = set(Practica.objects.filter(periodo=periodo, cedula__in=cedulas).values_list('cedula', flat=True))
    cumplidas = set(Practica.objects.filter(cedula__in=cedulas, estado='finalizado').values_list('cedula', flat=True))
    cuentas = {u.cedula: u for u in Usuario.objects.filter(rol='estudiante', cedula__in=cedulas)}
    nuevos, errores = [], []
    for f in filas:
        quien, semestre, condicion = f'{f["apellidos"]} {f["nombres"]}'.strip() or f['cedula'], entero(f['semestre'], 0), None
        for c in ('aprobada', 'matriculado'):
            if _sin_tildes(f['condicion'])[:7] == c[:7]:
                condicion = c
        if f['cedula'] in invalidas:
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
        elif f['cedula'] in cumplidas:
            errores.append(f'{quien}: ya cumplió sus prácticas en otro período')
        else:
            ya.add(f['cedula'])
            nuevos.append(Practica(
                periodo=periodo, carrera=carrera, cedula=f['cedula'], apellidos=f['apellidos'][:80].title(),
                nombres=f['nombres'][:80].title(), correo=f['correo'][:120].lower() or None, semestre=semestre,
                condicion=condicion, estudiante=cuentas.get(f['cedula']), horas_totales=req.horas_totales,
                creado_por=request.usuario_actual))
    Practica.objects.bulk_create(nuevos)
    return nuevos, errores


def _contexto_listado(request):
    periodo = periodo_seleccionado(request)
    carrera = Carrera.objects.filter(pk=entero(request.POST.get('carrera_id'), 0)).first()
    if not periodo:
        raise Aviso('Crea primero un período académico.')
    if not carrera:
        raise Aviso('Selecciona la carrera.')
    return carrera, requisito(carrera.id), periodo


def _agregar(request):
    fila = {c: (request.POST.get(c) or '').strip() for c in COLUMNAS}
    nuevos, errores = _habilitar(request, *_contexto_listado(request), [fila])
    if errores:
        raise Aviso(errores[0] + '.')
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'practica', nuevos[0].id, f'Habilitado: {nuevos[0]}')
    return f'{nuevos[0]} agregado al listado.'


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
    filas = [[c.strip() for c in f] for f in csv.reader(io.StringIO(contenido), delimiter=max(';,\t', key=primera.count))]
    filas = [f for f in filas if any(f)]
    if not filas:
        raise Aviso('El archivo está vacío.')
    orden = list(COLUMNAS)
    if not filas[0][0].replace(' ', '').isdigit():
        cabecera = [_sin_tildes(c) for c in filas.pop(0)]
        orden = [next((c for c in COLUMNAS if h.startswith(c)), None) for h in cabecera]
        faltan = [c for c in COLUMNAS if c not in orden and c != 'correo']
        if faltan:
            raise Aviso(f'Al archivo le faltan estas columnas: {", ".join(faltan)}.')
    salida = []
    for f in filas[:2000]:
        fila = dict.fromkeys(COLUMNAS, '')
        fila.update({c: v for c, v in zip(orden, f) if c})
        if fila['cedula'].isdigit():
            fila['cedula'] = fila['cedula'].zfill(10)  # Excel quita el cero inicial
        salida.append(fila)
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
    if p.documentos.exists() or p.resoluciones.exists():
        raise Aviso('Este expediente ya tiene documentos: usa la opción de retirar.')
    registrar_bitacora(request.usuario_actual.id, 'ELIMINAR', 'practica', p.id, f'Quitado del listado: {p} ({p.cedula})')
    nombre = str(p)
    p.delete()
    return f'{nombre} fue quitado del listado.'


def _enviar_listado(request):
    periodo = periodo_seleccionado(request)
    nuevos = list(Practica.objects.filter(periodo=periodo, enviado_en__isnull=True).select_related('estudiante'))
    if not nuevos:
        raise Aviso('No hay estudiantes nuevos por enviar.')
    tutores = list(Usuario.objects.filter(rol='tutor_academico', activo=True)) or list(
        Usuario.objects.filter(rol='coord_area', activo=True))
    if not tutores:
        raise Aviso('Aún no hay una cuenta de Tutor Académico. Pide al administrador que la cree.')
    Practica.objects.filter(pk__in=[p.pk for p in nuevos]).update(enviado_en=timezone.now())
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
    lista = list(visibles(request).order_by('apellidos', 'nombres'))
    carreras = list(Carrera.objects.order_by('nombre'))
    for c in carreras:
        c.req = requisito(c.id)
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
    if Resolucion.objects.filter(numero__iexact=numero).exists():
        raise Aviso('Ya existe una resolución con ese número.')
    tipo = 'inicio' if p.estado == 'memo_inicio' else 'fin'
    r = Resolucion.objects.create(practica=p, tipo=tipo, numero=numero, fecha=fecha, emitida_por=request.usuario_actual)
    p.estado = 'en_practica' if tipo == 'inicio' else 'finalizado'
    p.save(update_fields=['estado'])
    registrar_bitacora(request.usuario_actual.id, 'EMITIR', 'resolucion', r.id, f'Resolución de {tipo} {numero}: {p}')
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
    return render(request, 'coordinacion/resoluciones.html', {
        'pendientes': visibles(request).filter(estado__in=('memo_inicio', 'memo_fin')).order_by('apellidos', 'nombres'),
        'emitidas': Resolucion.objects.filter(practica__in=visibles(request))
        .select_related('practica__empresa', 'practica__memo_inicio', 'practica__memo_fin').order_by('-fecha', '-id'), 'hoy': hoy()})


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
    Formato.objects.update_or_create(tipo=tipo, defaults={
        'nombre_archivo': archivo.name[-200:], 'contenido': datos, 'actualizado_por': request.usuario_actual,
        'actualizado_en': timezone.now()})
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'formato', None, DOCUMENTOS[tipo])
    return f'Formato actualizado: {DOCUMENTOS[tipo]}.'


def _quitar_formato(request):
    if not Formato.objects.filter(tipo=request.POST.get('tipo')).delete()[0]:
        raise Aviso('Ese formato no está cargado.')
    registrar_bitacora(request.usuario_actual.id, 'ELIMINAR', 'formato', None, DOCUMENTOS.get(request.POST['tipo']))
    return 'Formato quitado.'


def _agregar_feriado(request):
    fecha = parse_fecha(request.POST.get('fecha'))
    if not fecha:
        raise Aviso('La fecha del feriado es obligatoria.')
    f, _ = Feriado.objects.update_or_create(fecha=fecha, defaults={'nombre': texto(request, 'nombre', 'Nombre', 3, 80)})
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'feriado', None, f'{fecha}: {f.nombre}')
    afectados = ActividadPlan.objects.filter(fecha=fecha, practica__estado='asignado').count()
    return f'Feriado {f.nombre} guardado.' + (
        f' {afectados} planificación(es) tienen ese día y deben recalcularse.' if afectados else '')


def _quitar_feriado(request):
    if not Feriado.objects.filter(fecha=parse_fecha(request.POST.get('fecha'))).delete()[0]:
        raise Aviso('El feriado seleccionado no existe.')
    registrar_bitacora(request.usuario_actual.id, 'ELIMINAR', 'feriado', None, request.POST['fecha'])
    return 'Feriado quitado.'


@requiere_rol('coordinador')
def formatos(request):
    if request.method == 'POST':
        return procesar(request, {'subir': _subir_formato, 'quitar': _quitar_formato,
                                  'feriado': _agregar_feriado, 'quitar_feriado': _quitar_feriado})
    cargados = {f.tipo: f for f in Formato.objects.defer('contenido').select_related('actualizado_por')}
    return render(request, 'coordinacion/formatos.html', {
        'formatos': [(t, n, cargados.get(t)) for t, n in DOCUMENTOS.items()], 'feriados': Feriado.objects.order_by('fecha')})


# ---------------------------------------------------------------------
# Solicitudes de corrección
# ---------------------------------------------------------------------
@requiere_rol('coordinador')
def coordinacion_solicitudes(request):
    error = success = None
    if request.method == 'POST':
        action = (request.POST.get('action') or '').strip()
        sol = SolicitudCorreccion.objects.select_related('estudiante').filter(pk=entero(request.POST.get('solicitud_id'), 0)).first()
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
                    sol.estado = 'aprobada' if action == 'aprobar' else 'rechazada'
                    sol.resuelta_por = request.usuario_actual
                    sol.motivo_rechazo = motivo if action == 'rechazar' else None
                    sol.save(update_fields=['estado', 'resuelta_por', 'motivo_rechazo'])
                    registrar_bitacora(request.usuario_actual.id, 'APROBAR' if action == 'aprobar' else 'RECHAZAR',
                                       'solicitud_correccion', sol.id, f'Corrección de {sol.campo} de {sol.estudiante}')
                est = Usuario.objects.get(pk=sol.estudiante_id)
                notificar(est, 'Resultado de solicitud de corrección', 'Resultado de tu solicitud de corrección',
                          f'Hola {est.nombres}, tu solicitud de corrección de "{sol.campo}" fue '
                          f'{"aprobada" if action == "aprobar" else "rechazada. Motivo: " + motivo}.')
                success = 'Solicitud aprobada; los datos del estudiante fueron actualizados.' if action == 'aprobar' \
                    else 'Solicitud rechazada.'
            except Exception as exc:
                error = msg_bd(exc, 'No se pudo resolver la solicitud.')

    filtro = request.GET.get('estado') or ('todas' if es_solo_lectura(periodo_seleccionado(request)) else 'pendiente')
    if filtro not in ('pendiente', 'aprobada', 'rechazada', 'todas'):
        filtro = 'pendiente'
    todas = list(solicitudes_periodo(request).select_related('estudiante__carrera', 'resuelta_por').order_by('-creada_en', '-id'))
    nombres_carrera = {c.id: c.nombre for c in Carrera.objects.all()}
    for s in todas:
        s.dato = {'cedula': 'Cédula', 'nombres': 'Nombres', 'apellidos': 'Apellidos', 'carrera': 'Carrera'}.get(s.campo, s.campo)
        s.nuevo_txt = nombres_carrera.get(entero(s.valor_nuevo), s.valor_nuevo) if s.campo == 'carrera' else s.valor_nuevo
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
    if request.method == 'POST' and (request.POST.get('action') or '') == 'reenviar':
        n = notificaciones_periodo(request).filter(pk=entero(request.POST.get('notificacion_id'), 0)).first()
        if not n:
            error = 'La notificación seleccionada no existe.'
        else:
            n = reenviar(n)
            if n.estado == 'enviado':
                success = f'Correo reenviado a {n.correo}.'
            else:
                error = f'El reenvío falló: {n.error}'
    notifs = list(notificaciones_periodo(request).select_related('usuario', 'periodo').order_by('-creada_en', '-id')[:300])
    for n in notifs:
        n.local = timezone.localtime(n.creada_en)
    eventos = sorted({n.evento for n in notifs})
    return render(request, 'coordinacion/notificaciones.html', {
        'notificaciones': notifs, 'eventos': eventos,
        'limite': 3, 'error': error, 'success': success,
    })
