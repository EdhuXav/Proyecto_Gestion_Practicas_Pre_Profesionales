"""Módulos de la tutora de prácticas (tutor académico) y del coordinador de área, que puede suplirla."""
from datetime import datetime, timedelta

from django.contrib.auth.hashers import make_password
from django.db.models import Count, Prefetch, Q
from django.shortcuts import render
from django.utils import timezone

from .auth import registrar_bitacora, requiere_rol
from .flujo import (
    DOCS_CIERRE, DOCUMENTOS, TUTORIA, Aviso, avanzar, avisar, cupos_usados, documentos_pendientes, generar_plan,
    horas_a_la_fecha, informes_requeridos, nombre_documento, practica_de, procesar, rechazar_documento,
    resumen_plan, retirar, texto, visibles,
)
from .models import Convenio, Documento, Empresa, Memo, Practica, TutorEmpresa, Usuario, Visita
from .utils import entero, es_solo_lectura, hoy, parse_fecha, periodo_seleccionado

POR_VENCER_DIAS = 60
RECIENTE_DIAS = 30
ESTADOS_CONVENIO = [('vigente', 'Vigentes'), ('reciente', 'Recién iniciados'), ('porvencer', 'Por vencer'),
                    ('vencido', 'Vencidos'), ('futuro', 'Por iniciar')]
HORARIOS = [('12345', 'Lunes a viernes'), ('123456', 'Lunes a sábado'), ('1234567', 'Todos los días'),
            ('67', 'Sábado y domingo')]
ACTIVOS = ('asignado', 'docs_inicio', 'memo_inicio', 'en_practica')


def estado_convenio(c):
    if c.fecha_fin < hoy():
        return 'vencido'
    if c.fecha_inicio > hoy():
        return 'futuro'
    if (c.fecha_fin - hoy()).days <= POR_VENCER_DIAS:
        return 'porvencer'
    return 'reciente' if (hoy() - c.fecha_inicio).days <= RECIENTE_DIAS else 'vigente'


def convenios_periodo(request):
    """Convenios a mostrar: en un período anterior, solo los que regían en sus fechas."""
    convenios = Convenio.objects.select_related('empresa')
    periodo = periodo_seleccionado(request)
    if es_solo_lectura(periodo):
        convenios = convenios.filter(fecha_inicio__lte=periodo.fecha_fin, fecha_fin__gte=periodo.fecha_inicio)
    return convenios


def usos_por_convenio(periodo):
    return dict(Practica.objects.filter(periodo=periodo, convenio__isnull=False).exclude(estado='retirado')
                .values_list('convenio_id').annotate(Count('id')))


def _solo_tutoria(request):
    if request.usuario_actual.rol not in TUTORIA:
        raise Aviso('Esta acción corresponde a la tutora de prácticas o al coordinador de área.')


# ---------------------------------------------------------------------
# Empresas
# ---------------------------------------------------------------------
def _datos_empresa(request, empresa):
    interna = request.POST.get('es_interna') == '1'
    ruc = texto(request, 'ruc', 'RUC')
    if not (ruc.isdigit() and len(ruc) == 13):
        raise Aviso('El RUC debe tener exactamente 13 dígitos.')
    if not interna and Empresa.objects.filter(ruc=ruc, es_interna=False).exclude(pk=empresa.pk).exists():
        raise Aviso('Ya existe una empresa con ese RUC.')
    correo = (request.POST.get('correo') or '').strip()
    if correo and ('@' not in correo or ' ' in correo):
        raise Aviso('El correo de contacto no es válido.')
    empresa.nombre, empresa.ruc, empresa.es_interna = texto(request, 'nombre', 'Nombre', maximo=150), ruc, interna
    empresa.ciudad = texto(request, 'ciudad', 'Ciudad', maximo=80)
    empresa.sector = texto(request, 'sector', 'Sector', maximo=80)
    empresa.direccion = texto(request, 'direccion', 'Dirección', maximo=200)
    empresa.actividad = texto(request, 'actividad', 'A qué se dedica', maximo=1000)
    empresa.responsable_laboral = texto(request, 'responsable', 'Persona de contacto', maximo=120)
    empresa.telefono = (request.POST.get('telefono') or '').strip()[:20] or None
    empresa.correo_contacto = correo[:120] or None
    empresa.save()


def _datos_convenio(request, convenio):
    inicio, fin = parse_fecha(request.POST.get('inicio')), parse_fecha(request.POST.get('fin'))
    if not inicio or not fin:
        raise Aviso('Las fechas de apertura y cierre del convenio son obligatorias.')
    if fin < inicio:
        raise Aviso('La fecha de cierre del convenio no puede ser anterior a la de apertura.')
    tipo = request.POST.get('tipo')
    if tipo not in ('especifico', 'marco'):
        raise Aviso('Selecciona el tipo de convenio.')
    cupos = (request.POST.get('cupos') or '').strip()
    if cupos and not 1 <= entero(cupos, 0) <= 500:
        raise Aviso('Los cupos deben ser un número entre 1 y 500, o quedar vacíos si no hay límite.')
    convenio.fecha_inicio, convenio.fecha_fin = inicio, fin
    convenio.tipo, convenio.cupos = tipo, entero(cupos)
    convenio.save()


def _crear_empresa(request):
    empresa = Empresa()
    _datos_empresa(request, empresa)
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'empresa', empresa.id, f'Empresa creada: {empresa.nombre}')
    if empresa.es_interna:
        return f'Departamento "{empresa.nombre}" registrado.'
    if request.POST.get('inicio') or request.POST.get('fin'):
        _datos_convenio(request, Convenio(empresa=empresa))
        return f'Empresa "{empresa.nombre}" registrada con su convenio.'
    return f'Empresa "{empresa.nombre}" registrada. Regístrale un convenio para poder asignar estudiantes.'


def _editar_empresa(request):
    empresa = Empresa.objects.filter(pk=entero(request.POST.get('empresa_id'), 0)).first()
    if not empresa:
        raise Aviso('La empresa seleccionada no existe.')
    _datos_empresa(request, empresa)
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'empresa', empresa.id, f'Empresa actualizada: {empresa.nombre}')
    return f'Empresa "{empresa.nombre}" actualizada.'


@requiere_rol(*TUTORIA)
def empresas(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_empresa, 'editar': _editar_empresa})
    periodo = periodo_seleccionado(request)
    ultimos = {c.empresa_id: c for c in convenios_periodo(request).order_by('fecha_fin')}
    lista = Empresa.objects.order_by('nombre')
    if es_solo_lectura(periodo):  # solo las que tenían convenio o estudiantes en ese período
        lista = lista.filter(Q(id__in=list(ultimos)) | Q(practica__periodo=periodo)).distinct()
    lista = list(lista)
    for e in lista:
        e.convenio_actual = ultimos.get(e.id)
        e.estado = 'interna' if e.es_interna else (estado_convenio(e.convenio_actual) if e.convenio_actual else 'sin')
    return render(request, 'tutoria/empresas.html', {'empresas': lista})


# ---------------------------------------------------------------------
# Convenios
# ---------------------------------------------------------------------
def _crear_convenio(request):
    _solo_tutoria(request)
    empresa = Empresa.objects.filter(pk=entero(request.POST.get('empresa_id'), 0), es_interna=False).first()
    if not empresa:
        raise Aviso('Selecciona una empresa.')
    convenio = Convenio(empresa=empresa)
    _datos_convenio(request, convenio)
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'convenio', convenio.id,
                       f'Convenio creado: {empresa.nombre} ({convenio.fecha_inicio} a {convenio.fecha_fin})')
    return f'Convenio de "{empresa.nombre}" registrado.'


def _editar_convenio(request):
    _solo_tutoria(request)
    convenio = Convenio.objects.select_related('empresa').filter(pk=entero(request.POST.get('convenio_id'), 0)).first()
    if not convenio:
        raise Aviso('El convenio seleccionado no existe.')
    _datos_convenio(request, convenio)
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'convenio', convenio.id,
                       f'Convenio actualizado: {convenio.empresa.nombre} ({convenio.fecha_inicio} a {convenio.fecha_fin})')
    return f'Convenio de "{convenio.empresa.nombre}" actualizado.'


@requiere_rol('coordinador', *TUTORIA)
def convenios(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_convenio, 'editar': _editar_convenio})
    usos = usos_por_convenio(periodo_seleccionado(request))
    lista = list(convenios_periodo(request).order_by('-fecha_fin', '-id'))
    for c in lista:
        c.estado, c.usados = estado_convenio(c), usos.get(c.id, 0)
        c.dias = (c.fecha_fin - hoy()).days
    return render(request, 'tutoria/convenios.html', {
        'convenios': lista, 'estados': ESTADOS_CONVENIO,
        'empresas': Empresa.objects.filter(es_interna=False).order_by('nombre'),
        'puede_editar': request.usuario_actual.rol in TUTORIA,
        'alertas': [c for c in lista if c.estado == 'porvencer'],
    })


# ---------------------------------------------------------------------
# Tutores laborales
# ---------------------------------------------------------------------
def _empresa_tutor(request):
    empresa = Empresa.objects.filter(pk=entero(request.POST.get('empresa_id'), 0)).first()
    if not empresa:
        raise Aviso('Selecciona la empresa o departamento del tutor.')
    return empresa


def _correo_libre(request, excluir=0):
    correo = texto(request, 'correo', 'Correo', maximo=120).lower()
    if '@' not in correo or ' ' in correo:
        raise Aviso('Ingresa un correo válido.')
    if Usuario.objects.filter(correo__iexact=correo).exclude(pk=excluir).exists():
        raise Aviso('Ya existe un usuario con ese correo.')
    return correo


def _clave(request):
    clave = request.POST.get('password') or ''
    if len(clave) < 8:
        raise Aviso('La contraseña debe tener al menos 8 caracteres.')
    return make_password(clave)


def _crear_tutor(request):
    cedula = texto(request, 'cedula', 'Cédula')
    if not (cedula.isdigit() and len(cedula) == 10):
        raise Aviso('La cédula debe tener exactamente 10 dígitos.')
    if Usuario.objects.filter(cedula=cedula).exists():
        raise Aviso('Ya existe un usuario con esa cédula.')
    empresa = _empresa_tutor(request)
    u = Usuario.objects.create(
        cedula=cedula, nombres=texto(request, 'nombres', 'Nombres', maximo=80),
        apellidos=texto(request, 'apellidos', 'Apellidos', maximo=80), correo=_correo_libre(request),
        password_hash=_clave(request), rol='tutor_laboral')
    TutorEmpresa.objects.create(usuario=u, empresa=empresa)
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'usuario', u.id, f'Tutor laboral creado: {u} ({empresa.nombre})')
    return f'Tutor laboral "{u}" registrado en {empresa.nombre}.'


def _tutor(request):
    u = Usuario.objects.filter(pk=entero(request.POST.get('tutor_id'), 0), rol='tutor_laboral').first()
    if not u:
        raise Aviso('El tutor seleccionado no existe.')
    return u


def _a_cargo(u):
    return Practica.objects.filter(tutor_laboral=u, estado__in=(*ACTIVOS, 'cierre'))


def _editar_tutor(request):
    u, empresa = _tutor(request), _empresa_tutor(request)
    if _a_cargo(u).exclude(empresa=empresa).exists():
        raise Aviso('Tiene practicantes en su empresa actual: asígnales otro tutor antes de cambiarlo de empresa.')
    u.correo = _correo_libre(request, u.pk)
    campos = ['correo']
    if request.POST.get('password'):
        u.password_hash = _clave(request)
        campos.append('password_hash')
    u.save(update_fields=campos)
    TutorEmpresa.objects.update_or_create(usuario=u, defaults={'empresa': empresa})
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'usuario', u.id, f'Tutor laboral actualizado: {u}')
    return f'Tutor laboral "{u}" actualizado.'


def _estado_tutor(request):
    u = _tutor(request)
    if u.activo and _a_cargo(u).exists():
        raise Aviso('Tiene practicantes a su cargo: asígnales otro tutor antes de desactivarlo.')
    u.activo = not u.activo
    u.save(update_fields=['activo'])
    estado = 'activada' if u.activo else 'desactivada'
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'usuario', u.id, f'Cuenta {estado}: {u}')
    return f'Cuenta {estado}: {u}.'


@requiere_rol(*TUTORIA)
def tutores(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_tutor, 'editar': _editar_tutor, 'estado': _estado_tutor})
    a_cargo = dict(Practica.objects.filter(periodo=periodo_seleccionado(request), tutor_laboral__isnull=False)
                   .exclude(estado='retirado').values_list('tutor_laboral_id').annotate(Count('id')))
    lista = list(Usuario.objects.filter(rol='tutor_laboral').select_related('tutoria__empresa').order_by('apellidos', 'nombres'))
    for u in lista:
        u.a_cargo = a_cargo.get(u.id, 0)
        u.empresa = u.tutoria.empresa if hasattr(u, 'tutoria') else None
    return render(request, 'tutoria/tutores.html', {'tutores': lista, 'empresas': Empresa.objects.order_by('nombre')})


# ---------------------------------------------------------------------
# Asignación del lugar de prácticas
# ---------------------------------------------------------------------
def _tutor_de(request, empresa):
    tutor = Usuario.objects.filter(pk=entero(request.POST.get('tutor_id'), 0), rol='tutor_laboral', activo=True,
                                   tutoria__empresa=empresa).first()
    if not tutor:
        raise Aviso('Selecciona un tutor laboral que pertenezca a esa empresa.')
    return tutor


def _convenio_con_cupo(p, empresa, inicio):
    """Convenio vigente y con cupo libre; None si es un departamento de la universidad."""
    if empresa.es_interna:
        return None
    vigentes = list(Convenio.objects.select_for_update().filter(
        empresa=empresa, fecha_inicio__lte=inicio, fecha_fin__gte=inicio).order_by('-fecha_fin'))
    if not vigentes:
        raise Aviso(f'{empresa.nombre} no tiene un convenio vigente en la fecha de inicio. Regístralo o renuévalo primero.')
    libre = next((c for c in vigentes if not c.cupos or cupos_usados(c.id, p.periodo_id, p.id) < c.cupos), None)
    if not libre:
        raise Aviso(f'El convenio de {empresa.nombre} ya tiene todos sus cupos ocupados en este período.')
    return libre


def _asignar(request):
    _solo_tutoria(request)
    p = practica_de(request, request.POST.get('practica_id'), 'habilitado', 'preferencia', 'asignado')
    empresa = Empresa.objects.filter(pk=entero(request.POST.get('empresa_id'), 0)).first()
    if not empresa:
        raise Aviso('Selecciona el lugar de prácticas.')
    tutor = _tutor_de(request, empresa)
    inicio = parse_fecha(request.POST.get('fecha_inicio'))
    if not inicio or not p.periodo.fecha_inicio <= inicio <= p.periodo.fecha_fin:
        raise Aviso(f'La fecha de inicio debe estar dentro del período ({p.periodo.fecha_inicio:%d/%m/%Y} al '
                    f'{p.periodo.fecha_fin:%d/%m/%Y}).')
    horas, dias = entero(request.POST.get('horas_diarias'), 0), request.POST.get('dias')
    if not 1 <= horas <= 8:
        raise Aviso('Las horas diarias deben estar entre 1 y 8.')
    if dias not in dict(HORARIOS):
        raise Aviso('Selecciona los días de trabajo.')
    try:
        entrada = datetime.strptime(request.POST.get('hora_entrada') or '', '%H:%M').time()
    except ValueError:
        raise Aviso('La hora de entrada no es válida.')
    convenio = _convenio_con_cupo(p, empresa, inicio)

    def datos_anexos():
        return (p.empresa_id, p.tutor_laboral_id, p.fecha_inicio, p.horas_diarias, p.dias_laborales, p.hora_entrada)
    antes, actividades = datos_anexos(), list(p.plan.order_by('fecha').values_list('actividad', flat=True))
    p.empresa, p.convenio, p.tutor_laboral = empresa, convenio, tutor
    p.asignado_por, p.asignado_en = request.usuario_actual, timezone.now()
    p.fecha_inicio, p.fecha_fin, p.horas_diarias, p.dias_laborales, p.hora_entrada = inicio, None, horas, dias, entrada
    p.estado, p.memo_inicio, p.horas_reconocidas, p.reanudacion = 'asignado', None, 0, None
    p.save()
    p.plan.all().delete()
    generar_plan(p, inicio, p.horas_totales, actividades)
    if p.plan.order_by('fecha').first().fecha != inicio:
        raise Aviso('La fecha de inicio cae en un feriado o en un día que no se trabaja.')
    if antes != datos_anexos():  # los anexos ya entregados tienen los datos anteriores
        p.documentos.exclude(estado='rechazado').update(
            estado='rechazado', observacion='Cambiaron los datos de tu asignación: vuelve a generar y firmar el documento.')
    registrar_bitacora(request.usuario_actual.id, 'ASIGNAR', 'practica', p.id, f'{p} asignado a {empresa.nombre}')
    avisar(p.estudiante, 'Lugar de prácticas asignado', 'Ya tienes lugar de prácticas',
           f'realizarás tus prácticas en {empresa.nombre} desde el {inicio:%d/%m/%Y}. Completa tu planificación y sube los '
           'documentos de inicio en el sistema.', p.periodo_id)
    avisar(tutor, 'Nuevo practicante', 'Tienes un nuevo practicante', f'{p} realizará sus prácticas contigo desde el '
           f'{inicio:%d/%m/%Y}.', p.periodo_id)
    aviso = ''
    if convenio and convenio.fecha_fin < p.fecha_fin:
        aviso = f' Atención: el convenio vence el {convenio.fecha_fin:%d/%m/%Y}, antes de que termine.'
    return f'{p} fue asignado a {empresa.nombre}: del {inicio:%d/%m/%Y} al {p.fecha_fin:%d/%m/%Y}.{aviso}'


def _cambiar_tutor(request):
    _solo_tutoria(request)
    p = practica_de(request, request.POST.get('practica_id'), *ACTIVOS)
    p.tutor_laboral = _tutor_de(request, p.empresa)
    p.save(update_fields=['tutor_laboral'])
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'practica', p.id, f'Nuevo tutor laboral de {p}: {p.tutor_laboral}')
    avisar(p.estudiante, 'Cambio de tutor laboral', 'Cambió tu tutor laboral', f'tu nuevo tutor laboral es {p.tutor_laboral}.',
           p.periodo_id)
    return f'El nuevo tutor laboral de {p} es {p.tutor_laboral}.'


def _retirar(request):
    if request.usuario_actual.rol not in (*TUTORIA, 'coordinador'):
        raise Aviso('No puedes retirar estudiantes del listado.')
    p = practica_de(request, request.POST.get('practica_id'))
    if p.estado in ('finalizado', 'retirado'):
        raise Aviso('Este expediente ya está cerrado.')
    retirar(p, texto(request, 'motivo', 'Motivo', 5))
    registrar_bitacora(request.usuario_actual.id, 'RETIRAR', 'practica', p.id, f'{p}: {p.motivo_retiro}')
    return f'{p} fue retirado del listado.'


def _reactivar(request):
    if request.usuario_actual.rol != 'coordinador':
        raise Aviso('Solo la coordinación puede reactivar un expediente.')
    p = practica_de(request, request.POST.get('practica_id'), 'retirado')
    p.motivo_retiro = None
    if p.resoluciones.filter(tipo='inicio').exists():  # ya tenía resolución: continúa donde estaba
        if not p.empresa.es_interna:
            Convenio.objects.select_for_update().get(pk=p.convenio_id)
            if p.convenio.cupos and cupos_usados(p.convenio_id, p.periodo_id, p.id) >= p.convenio.cupos:
                raise Aviso(f'Su cupo en {p.empresa.nombre} ya fue ocupado por otro estudiante.')
        p.estado = 'en_practica'
    else:
        p.estado, p.modalidad, p.preferencia, p.pref_empresa, p.pref_detalle = 'habilitado', 'empresa', None, None, None
        p.empresa = p.convenio = p.tutor_laboral = p.memo_inicio = p.memo_fin = p.fecha_inicio = p.fecha_fin = None
        p.plan.all().delete()
        p.documentos.exclude(estado='rechazado').update(estado='rechazado', observacion='El expediente se reactivó.')
    p.save()
    registrar_bitacora(request.usuario_actual.id, 'REACTIVAR', 'practica', p.id, str(p))
    return f'{p} volvió al proceso ({p.get_estado_display().lower()}).'


ACCIONES_PRACTICA = {'asignar': _asignar, 'cambiar_tutor': _cambiar_tutor, 'retirar': _retirar, 'reactivar': _reactivar}


@requiere_rol('coordinador', 'tutor_laboral', *TUTORIA)
def estudiantes(request):
    if request.method == 'POST':
        return procesar(request, ACCIONES_PRACTICA)
    periodo, rol = periodo_seleccionado(request), request.usuario_actual.rol
    lista = list(visibles(request).order_by('apellidos', 'nombres'))
    ctx = {'practicas': lista, 'estados': Practica.ESTADOS, 'asigna': rol in TUTORIA, 'es_coordinador': rol == 'coordinador'}
    if rol in TUTORIA:
        con_convenio, usos = {}, usos_por_convenio(periodo)
        for c in Convenio.objects.filter(fecha_fin__gte=hoy()):
            con_convenio.setdefault(c.empresa_id, []).append(c)
        lugares = []
        for e in Empresa.objects.order_by('es_interna', 'nombre'):
            cs = con_convenio.get(e.id, [])
            if e.es_interna:
                e.cupo = 'departamento de la universidad'
            elif not cs:
                continue
            elif any(not c.cupos for c in cs):
                e.cupo = 'sin límite de cupos'
            else:
                e.cupo = f'{sum(max(0, c.cupos - usos.get(c.id, 0)) for c in cs)} cupos libres'
            lugares.append(e)
        ctx.update(lugares=lugares, horarios=HORARIOS,
                   tutores=Usuario.objects.filter(rol='tutor_laboral', activo=True, tutoria__isnull=False)
                   .select_related('tutoria').order_by('apellidos', 'nombres'))
    return render(request, 'tutoria/estudiantes.html', ctx)


# ---------------------------------------------------------------------
# Revisión de documentos
# ---------------------------------------------------------------------
def _documento(request):
    d = documentos_pendientes(request).defer('contenido').filter(pk=entero(request.POST.get('documento_id'), 0)).first()
    if not d:
        raise Aviso('El documento ya fue revisado o no te corresponde revisarlo.')
    p = practica_de(request, d.practica_id)
    d.refresh_from_db(fields=['estado'])
    if d.estado != 'pendiente':
        raise Aviso('El documento ya fue revisado por otra persona.')
    return d, p


def _aprobar(request):
    d, p = _documento(request)
    if d.tipo == 'anexo2':
        problemas = resumen_plan(p)[2]
        if problemas:
            raise Aviso(f'La planificación no cumple: {problemas[0]}')
    d.estado, d.observacion = 'aprobado', None
    d.revisado_por, d.revisado_en = request.usuario_actual, timezone.now()
    d.save(update_fields=['estado', 'observacion', 'revisado_por', 'revisado_en'])
    registrar_bitacora(request.usuario_actual.id, 'APROBAR', 'documento', d.id, f'{nombre_documento(d.tipo, d.numero)} de {p}')
    antes = p.estado
    avanzar(p)
    if p.estado != antes:
        avisar(p.estudiante, 'Documentos aprobados', 'Tus documentos fueron aprobados',
               f'se aprobaron todos los documentos de esta etapa. Estado actual: {p.get_estado_display()}.', p.periodo_id)
        return f'Documento aprobado. {p} pasó a: {p.get_estado_display()}.'
    return f'Documento de {p} aprobado.'


def _rechazar(request):
    d, p = _documento(request)
    rechazar_documento(p, d, texto(request, 'observacion', 'Qué debe corregir', 5), request.usuario_actual)
    registrar_bitacora(request.usuario_actual.id, 'RECHAZAR', 'documento', d.id, f'{nombre_documento(d.tipo, d.numero)} de {p}')
    return f'Documento devuelto a {p} con tus observaciones.'


@requiere_rol('tutor_laboral', *TUTORIA)
def documentos(request):
    if request.method == 'POST':
        return procesar(request, {'aprobar': _aprobar, 'rechazar': _rechazar})
    pendientes = set(documentos_pendientes(request).values_list('id', flat=True))
    docs = Documento.objects.filter(practica__in=visibles(request)).exclude(practica__estado='retirado')
    tipos = DOCUMENTOS
    if request.usuario_actual.rol == 'tutor_laboral':
        docs, tipos = docs.filter(tipo__in=DOCS_CIERRE), {t: DOCUMENTOS[t] for t in DOCS_CIERRE}
    lista = list(docs.defer('contenido').select_related('practica__empresa', 'revisado_por').order_by('-subido_en')[:1000])
    for d in lista:
        d.nombre, d.revisable = nombre_documento(d.tipo, d.numero), d.id in pendientes
        d.grupo = 'mios' if d.revisable else d.estado
    return render(request, 'tutoria/documentos.html', {'documentos': lista, 'tipos': tipos.items(), 'pendientes': len(pendientes)})


# ---------------------------------------------------------------------
# Memos
# ---------------------------------------------------------------------
def _crear_memo(request):
    tipo = request.POST.get('tipo')
    if tipo not in ('inicio', 'fin'):
        raise Aviso('El tipo de memo no es válido.')
    numero, fecha = texto(request, 'numero', 'Número de memo', maximo=60), parse_fecha(request.POST.get('fecha'))
    if not fecha or fecha > hoy():
        raise Aviso('La fecha del memo es obligatoria y no puede ser futura.')
    if Memo.objects.filter(numero__iexact=numero).exists():
        raise Aviso('Ya existe un memo con ese número.')
    estado, nuevo = ('docs_inicio', 'memo_inicio') if tipo == 'inicio' else ('cierre', 'memo_fin')
    elegidas = [practica_de(request, pk, estado) for pk in sorted({entero(x, 0) for x in request.POST.getlist('practicas')})]
    if not elegidas:
        raise Aviso('Selecciona al menos un estudiante.')
    memo = Memo.objects.create(periodo=periodo_seleccionado(request), tipo=tipo, numero=numero, fecha=fecha,
                               emitido_por=request.usuario_actual)
    for p in elegidas:
        setattr(p, nuevo, memo)
        p.estado = nuevo
        p.save(update_fields=[nuevo, 'estado'])
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'memo', memo.id, f'Memo {numero} ({tipo}): {len(elegidas)} estudiante(s)')
    for c in Usuario.objects.filter(rol='coordinador', activo=True):
        avisar(c, 'Memo recibido', f'Memo {numero}', f'se emitió el memo {numero} con {len(elegidas)} estudiante(s) que esperan '
               f'su resolución de {tipo}.', memo.periodo_id)
    return f'Memo {numero} enviado a coordinación con {len(elegidas)} estudiante(s).'


@requiere_rol(*TUTORIA)
def memos(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_memo})
    ps = visibles(request).order_by('apellidos', 'nombres')
    lista = list(Memo.objects.filter(periodo=periodo_seleccionado(request)).select_related('emitido_por')
                 .annotate(n_inicio=Count('practicas_inicio', distinct=True), n_fin=Count('practicas_fin', distinct=True))
                 .order_by('-fecha', '-id'))
    return render(request, 'tutoria/memos.html', {
        'memos': lista, 'hoy': hoy(),
        'grupos': [('inicio', 'Memo de inicio', list(ps.filter(estado='docs_inicio'))),
                   ('fin', 'Memo de culminación', list(ps.filter(estado='cierre')))]})


# ---------------------------------------------------------------------
# Seguimiento y visitas
# ---------------------------------------------------------------------
def _visita(request):
    p = practica_de(request, request.POST.get('practica_id'), 'en_practica', 'cierre')
    fecha = parse_fecha(request.POST.get('fecha'))
    if not fecha or not p.fecha_inicio <= fecha <= hoy():
        raise Aviso('La fecha de la visita debe estar entre el inicio de las prácticas y hoy.')
    if request.POST.get('cumple') not in ('1', '0'):
        raise Aviso('Indica si el estudiante está cumpliendo.')
    v = Visita.objects.create(practica=p, fecha=fecha, cumple=request.POST['cumple'] == '1',
                              observaciones=texto(request, 'observaciones', 'Observaciones', 5),
                              registrada_por=request.usuario_actual)
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'visita', v.id, f'Visita a {p} en {p.lugar}')
    return f'Visita a {p} registrada.'


def en_curso(request):
    """Expedientes con resolución de inicio, con sus horas, informes y última visita."""
    practicas = list(
        visibles(request).filter(modalidad='empresa', estado__in=('en_practica', 'cierre', 'memo_fin', 'finalizado'))
        .prefetch_related('plan', 'visitas', Prefetch('documentos', Documento.objects.defer('contenido')))
        .order_by('apellidos', 'nombres'))
    for p in practicas:
        p.horas = horas_a_la_fecha(p)
        p.pct = round(p.horas * 100 / p.horas_totales)
        entregados = {d.numero for d in p.documentos.all() if d.tipo == 'informe_mensual' and d.estado != 'rechazado'}
        informes = informes_requeridos(p)
        p.informes, p.entregados = len(informes), len(entregados)
        p.atrasados = [n for n, _, hasta in informes if hasta < hoy() and n not in entregados]
        p.ultima = max(p.visitas.all(), key=lambda v: v.fecha, default=None)
        p.sin_visita = p.estado == 'en_practica' and p.fecha_inicio <= hoy() and (
            not p.ultima or p.ultima.fecha < hoy() - timedelta(days=30))
    return practicas


@requiere_rol(*TUTORIA)
def seguimiento(request):
    if request.method == 'POST':
        return procesar(request, {'visita': _visita})
    return render(request, 'tutoria/seguimiento.html', {'practicas': en_curso(request), 'hoy': hoy()})
