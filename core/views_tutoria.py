"""Módulos de la tutora de prácticas (tutor académico) y del coordinador de área, que puede suplirla.

No usa el ORM: lee con vistas y funciones y escribe con procedimientos (sql/programables/14_tutoria.sql
y los anteriores). Los modelos solo sirven de contenedor: a_modelo los carga sin consultar la base."""
from datetime import datetime
from types import SimpleNamespace

from django.contrib.auth.hashers import make_password
from django.shortcuts import render

from .auth import registrar_bitacora, requiere_rol
from .bd import a_modelo, fila, filas, valor
from .flujo import (
    DOCS_CIERRE, DOCUMENTOS, TUTORIA, Aviso, avanzar, avisar, nombre_documento, practica_de, procesar,
    rechazar_documento, resumen_plan, retirar, texto,
)
from .models import Convenio, Documento, Memo, Practica, TutorEmpresa, Usuario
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


def _claves(request):
    """[usuario, período elegido]: los parámetros con que la base decide qué puede ver."""
    periodo = periodo_seleccionado(request)
    return [request.usuario_actual.id, periodo.id if periodo else None]


def _periodo_lectura(request):
    """[período elegido, si solo se consulta]: en un período anterior se muestra lo que regía en sus fechas."""
    periodo = periodo_seleccionado(request)
    return [periodo.id if periodo else None, es_solo_lectura(periodo)]


def _empresa(request):
    """Empresa enviada en el formulario, o None."""
    return fila('SELECT * FROM v_empresa WHERE id = %s', [entero(request.POST.get('empresa_id'), 0)])


def _solo_tutoria(request):
    if request.usuario_actual.rol not in TUTORIA:
        raise Aviso('Esta acción corresponde a la tutora de prácticas o al coordinador de área.')


# ---------------------------------------------------------------------
# Empresas
# ---------------------------------------------------------------------
def _guardar_empresa(request, empresa_id=None):
    """Valida el formulario y crea o actualiza la empresa."""
    interna = request.POST.get('es_interna') == '1'
    ruc = texto(request, 'ruc', 'RUC')
    if not (ruc.isdigit() and len(ruc) == 13):
        raise Aviso('El RUC debe tener exactamente 13 dígitos.')
    if not interna and valor('SELECT count(*) FROM v_empresa WHERE ruc = %s AND NOT es_interna AND id IS DISTINCT FROM %s',
                             [ruc, empresa_id]):
        raise Aviso('Ya existe una empresa con ese RUC.')
    correo = (request.POST.get('correo') or '').strip()
    if correo and ('@' not in correo or ' ' in correo):
        raise Aviso('El correo de contacto no es válido.')
    nombre = texto(request, 'nombre', 'Nombre', maximo=150)
    empresa_id = valor('CALL sp_guardar_empresa(%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)', [
        empresa_id, nombre, ruc, interna,
        texto(request, 'ciudad', 'Ciudad', maximo=80),
        texto(request, 'sector', 'Sector', maximo=80),
        texto(request, 'direccion', 'Dirección', maximo=200),
        texto(request, 'actividad', 'A qué se dedica', maximo=1000),
        texto(request, 'responsable', 'Persona de contacto', maximo=120),
        (request.POST.get('telefono') or '').strip()[:20] or None,
        correo[:120] or None])
    return SimpleNamespace(id=empresa_id, nombre=nombre, es_interna=interna)


def _guardar_convenio(request, empresa_id, convenio_id=None):
    """Valida el formulario y crea o actualiza el convenio."""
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
    convenio_id = valor('CALL sp_guardar_convenio(%s, %s, %s, %s, %s, %s)',
                        [convenio_id, empresa_id, inicio, fin, tipo, entero(cupos)])
    return SimpleNamespace(id=convenio_id, fecha_inicio=inicio, fecha_fin=fin)


def _crear_empresa(request):
    empresa = _guardar_empresa(request)
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'empresa', empresa.id, f'Empresa creada: {empresa.nombre}')
    if empresa.es_interna:
        return f'Departamento "{empresa.nombre}" registrado.'
    if request.POST.get('inicio') or request.POST.get('fin'):
        _guardar_convenio(request, empresa.id)
        return f'Empresa "{empresa.nombre}" registrada con su convenio.'
    return f'Empresa "{empresa.nombre}" registrada. Regístrale un convenio para poder asignar estudiantes.'


def _editar_empresa(request):
    empresa = _empresa(request)
    if not empresa:
        raise Aviso('La empresa seleccionada no existe.')
    empresa = _guardar_empresa(request, empresa.id)
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'empresa', empresa.id, f'Empresa actualizada: {empresa.nombre}')
    return f'Empresa "{empresa.nombre}" actualizada.'


@requiere_rol(*TUTORIA)
def empresas(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_empresa, 'editar': _editar_empresa})
    lista = filas('SELECT e.*, f.convenio_inicio, f.convenio_fin FROM fn_empresas_periodo(%s, %s) f '
                  'JOIN v_empresa e ON e.id = f.empresa_id ORDER BY e.nombre, e.id', _periodo_lectura(request))
    for e in lista:
        e.convenio_actual = SimpleNamespace(fecha_inicio=e.convenio_inicio, fecha_fin=e.convenio_fin) if e.convenio_fin else None
        e.estado = 'interna' if e.es_interna else (estado_convenio(e.convenio_actual) if e.convenio_actual else 'sin')
    return render(request, 'tutoria/empresas.html', {'empresas': lista})


# ---------------------------------------------------------------------
# Convenios
# ---------------------------------------------------------------------
def _crear_convenio(request):
    _solo_tutoria(request)
    empresa = _empresa(request)
    if not empresa or empresa.es_interna:
        raise Aviso('Selecciona una empresa.')
    convenio = _guardar_convenio(request, empresa.id)
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'convenio', convenio.id,
                       f'Convenio creado: {empresa.nombre} ({convenio.fecha_inicio} a {convenio.fecha_fin})')
    return f'Convenio de "{empresa.nombre}" registrado.'


def _editar_convenio(request):
    _solo_tutoria(request)
    actual = fila('SELECT * FROM v_convenio WHERE id = %s', [entero(request.POST.get('convenio_id'), 0)])
    if not actual:
        raise Aviso('El convenio seleccionado no existe.')
    convenio, nombre = _guardar_convenio(request, actual.empresa_id, actual.id), actual.empresa__nombre
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'convenio', convenio.id,
                       f'Convenio actualizado: {nombre} ({convenio.fecha_inicio} a {convenio.fecha_fin})')
    return f'Convenio de "{nombre}" actualizado.'


@requiere_rol('coordinador', *TUTORIA)
def convenios(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_convenio, 'editar': _editar_convenio})
    lista = []
    for f in filas('SELECT c.*, f.usados FROM fn_convenios_periodo(%s, %s) f JOIN v_convenio c ON c.id = f.convenio_id '
                   'ORDER BY c.fecha_fin DESC, c.id DESC', _periodo_lectura(request)):
        c = a_modelo(Convenio, f)
        c.estado, c.usados, c.dias = estado_convenio(c), f.usados, (c.fecha_fin - hoy()).days
        lista.append(c)
    return render(request, 'tutoria/convenios.html', {
        'convenios': lista, 'estados': ESTADOS_CONVENIO,
        'empresas': filas('SELECT id, nombre FROM v_empresa WHERE NOT es_interna ORDER BY nombre, id'),
        'puede_editar': request.usuario_actual.rol in TUTORIA,
        'alertas': [c for c in lista if c.estado == 'porvencer'],
    })


# ---------------------------------------------------------------------
# Tutores laborales
# ---------------------------------------------------------------------
def _empresa_tutor(request):
    empresa = _empresa(request)
    if not empresa:
        raise Aviso('Selecciona la empresa o departamento del tutor.')
    return empresa


def _correo_libre(request, excluir=None):
    correo = texto(request, 'correo', 'Correo', maximo=120).lower()
    if '@' not in correo or ' ' in correo:
        raise Aviso('Ingresa un correo válido.')
    if valor('SELECT fn_usuario_registrado(NULL, %s, %s)', [correo, excluir]):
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
    if valor('SELECT fn_usuario_registrado(%s, NULL)', [cedula]):
        raise Aviso('Ya existe un usuario con esa cédula.')
    empresa = _empresa_tutor(request)
    u = Usuario(cedula=cedula, nombres=texto(request, 'nombres', 'Nombres', maximo=80),
                apellidos=texto(request, 'apellidos', 'Apellidos', maximo=80), correo=_correo_libre(request))
    u.id = valor('CALL sp_crear_tutor_laboral(%s, %s, %s, %s, %s, %s, NULL)',
                 [u.cedula, u.nombres, u.apellidos, u.correo, _clave(request), empresa.id])
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'usuario', u.id, f'Tutor laboral creado: {u} ({empresa.nombre})')
    return f'Tutor laboral "{u}" registrado en {empresa.nombre}.'


def _tutor(request):
    f = fila('SELECT * FROM v_tutor_laboral WHERE id = %s', [entero(request.POST.get('tutor_id'), 0)])
    if not f:
        raise Aviso('El tutor seleccionado no existe.')
    return a_modelo(Usuario, f)


def _editar_tutor(request):
    u, empresa = _tutor(request), _empresa_tutor(request)
    if valor('SELECT fn_tutor_a_cargo(%s, %s)', [u.id, empresa.id]):
        raise Aviso('Tiene practicantes en su empresa actual: asígnales otro tutor antes de cambiarlo de empresa.')
    valor('CALL sp_actualizar_tutor_laboral(%s, %s, %s, %s)',
          [u.id, _correo_libre(request, u.id), _clave(request) if request.POST.get('password') else None, empresa.id])
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'usuario', u.id, f'Tutor laboral actualizado: {u}')
    return f'Tutor laboral "{u}" actualizado.'


def _estado_tutor(request):
    u = _tutor(request)
    if u.activo and valor('SELECT fn_tutor_a_cargo(%s)', [u.id]):
        raise Aviso('Tiene practicantes a su cargo: asígnales otro tutor antes de desactivarlo.')
    u.activo = valor('CALL sp_cambiar_estado_tutor(%s, %s)', [u.id, not u.activo])
    estado = 'activada' if u.activo else 'desactivada'
    registrar_bitacora(request.usuario_actual.id, 'ACTUALIZAR', 'usuario', u.id, f'Cuenta {estado}: {u}')
    return f'Cuenta {estado}: {u}.'


@requiere_rol(*TUTORIA)
def tutores(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_tutor, 'editar': _editar_tutor, 'estado': _estado_tutor})
    lista = filas('SELECT t.*, coalesce(f.total, 0) AS a_cargo FROM v_tutor_laboral t '
                  'LEFT JOIN fn_practicantes_tutor(%s) f ON f.tutor_id = t.id '
                  'ORDER BY t.apellidos, t.nombres, t.id', _periodo_lectura(request)[:1])
    for u in lista:
        u.empresa = SimpleNamespace(id=u.empresa_id, nombre=u.empresa_nombre) if u.empresa_id else None
    return render(request, 'tutoria/tutores.html', {
        'tutores': lista, 'empresas': filas('SELECT id, nombre FROM v_empresa ORDER BY nombre, id')})


# ---------------------------------------------------------------------
# Asignación del lugar de prácticas
# ---------------------------------------------------------------------
def _tutor_de(request, empresa_id):
    f = fila('SELECT * FROM v_tutor_laboral WHERE id = %s AND activo AND empresa_id = %s',
             [entero(request.POST.get('tutor_id'), 0), empresa_id])
    if not f:
        raise Aviso('Selecciona un tutor laboral que pertenezca a esa empresa.')
    return a_modelo(Usuario, f)


def _asignar(request):
    _solo_tutoria(request)
    p = practica_de(request, request.POST.get('practica_id'), 'habilitado', 'preferencia', 'asignado')
    empresa = _empresa(request)
    if not empresa:
        raise Aviso('Selecciona el lugar de prácticas.')
    tutor = _tutor_de(request, empresa.id)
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
    r = fila('CALL sp_asignar_practica(%s, %s, %s, %s, %s, %s, %s, %s, NULL, NULL)',
             [p.id, empresa.id, tutor.id, request.usuario_actual.id, inicio, horas, dias, entrada])
    registrar_bitacora(request.usuario_actual.id, 'ASIGNAR', 'practica', p.id, f'{p} asignado a {empresa.nombre}')
    avisar(p.estudiante, 'Lugar de prácticas asignado', 'Ya tienes lugar de prácticas',
           f'realizarás tus prácticas en {empresa.nombre} desde el {inicio:%d/%m/%Y}. Completa tu planificación y sube los '
           'documentos de inicio en el sistema.', p.periodo_id)
    avisar(tutor, 'Nuevo practicante', 'Tienes un nuevo practicante', f'{p} realizará sus prácticas contigo desde el '
           f'{inicio:%d/%m/%Y}.', p.periodo_id)
    aviso = ''
    if r.p_convenio_fin and r.p_convenio_fin < r.p_fecha_fin:
        aviso = f' Atención: el convenio vence el {r.p_convenio_fin:%d/%m/%Y}, antes de que termine.'
    return f'{p} fue asignado a {empresa.nombre}: del {inicio:%d/%m/%Y} al {r.p_fecha_fin:%d/%m/%Y}.{aviso}'


def _cambiar_tutor(request):
    _solo_tutoria(request)
    p = practica_de(request, request.POST.get('practica_id'), *ACTIVOS)
    p.tutor_laboral = _tutor_de(request, p.empresa_id)
    valor('CALL sp_cambiar_tutor_practica(%s, %s)', [p.id, p.tutor_laboral_id])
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
    p.estado = valor('CALL sp_reactivar_practica(%s, NULL)', [p.id])
    registrar_bitacora(request.usuario_actual.id, 'REACTIVAR', 'practica', p.id, str(p))
    return f'{p} volvió al proceso ({p.get_estado_display().lower()}).'


ACCIONES_PRACTICA = {'asignar': _asignar, 'cambiar_tutor': _cambiar_tutor, 'retirar': _retirar, 'reactivar': _reactivar}


def _practicas(claves, *estados):
    """Expedientes que el usuario puede ver, opcionalmente solo los que están en ciertos estados."""
    return [a_modelo(Practica, f) for f in
            filas('SELECT v.* FROM fn_practicas_visibles(%s, %s) f JOIN v_practica_completa v ON v.id = f.id '
                  'WHERE %s OR v.estado = ANY(%s::TEXT[]) ORDER BY v.apellidos, v.nombres, v.id',
                  [*claves, not estados, list(estados)])]


@requiere_rol('coordinador', 'tutor_laboral', *TUTORIA)
def estudiantes(request):
    if request.method == 'POST':
        return procesar(request, ACCIONES_PRACTICA)
    rol, claves = request.usuario_actual.rol, _claves(request)
    ctx = {'practicas': _practicas(claves), 'estados': Practica.ESTADOS, 'asigna': rol in TUTORIA,
           'es_coordinador': rol == 'coordinador'}
    if rol in TUTORIA:
        lugares = filas('SELECT * FROM fn_lugares_asignables(%s, %s) ORDER BY es_interna, nombre, id', [claves[1], hoy()])
        for e in lugares:
            e.cupo = ('departamento de la universidad' if e.es_interna else
                      'sin límite de cupos' if e.libres is None else f'{e.libres} cupos libres')
        tutores = []
        for f in filas('SELECT * FROM v_tutor_laboral WHERE activo AND empresa_id IS NOT NULL ORDER BY apellidos, nombres, id'):
            t = a_modelo(Usuario, f)
            t.tutoria = TutorEmpresa(usuario_id=f.id, empresa_id=f.empresa_id)
            tutores.append(t)
        ctx.update(lugares=lugares, horarios=HORARIOS, tutores=tutores)
    return render(request, 'tutoria/estudiantes.html', ctx)


# ---------------------------------------------------------------------
# Revisión de documentos
# ---------------------------------------------------------------------
def _documento(request):
    d = fila('SELECT d.* FROM fn_documentos_pendientes(%s, %s) f JOIN v_documento_revision d ON d.id = f.id WHERE d.id = %s',
             [*_claves(request), entero(request.POST.get('documento_id'), 0)])
    if not d:
        raise Aviso('El documento ya fue revisado o no te corresponde revisarlo.')
    p = practica_de(request, d.practica_id)
    # Se relee con el expediente ya bloqueado.
    if valor('SELECT estado FROM v_documento_revision WHERE id = %s', [d.id]) != 'pendiente':
        raise Aviso('El documento ya fue revisado por otra persona.')
    return d, p


def _aprobar(request):
    d, p = _documento(request)
    if d.tipo == 'anexo2':
        problemas = resumen_plan(p)[2]
        if problemas:
            raise Aviso(f'La planificación no cumple: {problemas[0]}')
    valor('CALL sp_aprobar_documento(%s, %s)', [d.id, request.usuario_actual.id])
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
    claves, laboral = _claves(request), request.usuario_actual.rol == 'tutor_laboral'
    pendientes = {f.id for f in filas('SELECT id FROM fn_documentos_pendientes(%s, %s)', claves)}
    tipos = {t: DOCUMENTOS[t] for t in DOCS_CIERRE} if laboral else DOCUMENTOS
    lista = [a_modelo(Documento, f) for f in
             filas('SELECT d.* FROM fn_practicas_visibles(%s, %s) f JOIN v_documento_revision d ON d.practica_id = f.id '
                   'WHERE d.practica__estado <> %s AND d.tipo = ANY(%s::TEXT[]) ORDER BY d.subido_en DESC, d.id DESC LIMIT 1000',
                   [*claves, 'retirado', list(tipos)])]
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
    if valor('SELECT count(*) FROM v_memo WHERE lower(numero) = lower(%s)', [numero]):
        raise Aviso('Ya existe un memo con ese número.')
    estado = 'docs_inicio' if tipo == 'inicio' else 'cierre'
    elegidas = [practica_de(request, pk, estado) for pk in sorted({entero(x, 0) for x in request.POST.getlist('practicas')})]
    if not elegidas:
        raise Aviso('Selecciona al menos un estudiante.')
    periodo_id = _claves(request)[1]
    memo_id = valor('CALL sp_crear_memo(%s, %s, %s, %s, %s, %s, NULL)',
                    [periodo_id, tipo, numero, fecha, request.usuario_actual.id, [p.id for p in elegidas]])
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'memo', memo_id, f'Memo {numero} ({tipo}): {len(elegidas)} estudiante(s)')
    for c in filas('SELECT id, nombres, correo FROM v_coordinador_activo ORDER BY id'):
        avisar(c, 'Memo recibido', f'Memo {numero}', f'se emitió el memo {numero} con {len(elegidas)} estudiante(s) que esperan '
               f'su resolución de {tipo}.', periodo_id)
    return f'Memo {numero} enviado a coordinación con {len(elegidas)} estudiante(s).'


@requiere_rol(*TUTORIA)
def memos(request):
    if request.method == 'POST':
        return procesar(request, {'crear': _crear_memo})
    claves, lista = _claves(request), []
    for f in filas('SELECT m.*, n.n_inicio, n.n_fin FROM v_memo m JOIN v_memo_estudiantes n ON n.memo_id = m.id '
                   'WHERE m.periodo_id = %s ORDER BY m.fecha DESC, m.id DESC', [claves[1]]):
        m = a_modelo(Memo, f)
        m.n_inicio, m.n_fin = f.n_inicio, f.n_fin
        lista.append(m)
    return render(request, 'tutoria/memos.html', {
        'memos': lista, 'hoy': hoy(),
        'grupos': [('inicio', 'Memo de inicio', _practicas(claves, 'docs_inicio')),
                   ('fin', 'Memo de culminación', _practicas(claves, 'cierre'))]})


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
    visita_id = valor('CALL sp_registrar_visita(%s, %s, %s, %s, %s, NULL)',
                      [p.id, fecha, request.POST['cumple'] == '1', texto(request, 'observaciones', 'Observaciones', 5),
                       request.usuario_actual.id])
    registrar_bitacora(request.usuario_actual.id, 'CREAR', 'visita', visita_id, f'Visita a {p} en {p.lugar}')
    return f'Visita a {p} registrada.'


def en_curso(request):
    """Expedientes con resolución de inicio, con sus horas, informes y última visita."""
    practicas = []
    for f in filas('SELECT v.*, s.* FROM fn_seguimiento(%s, %s, %s) s JOIN v_practica_completa v ON v.id = s.practica_id '
                   'ORDER BY v.apellidos, v.nombres, v.id', [*_claves(request), hoy()]):
        p = a_modelo(Practica, f)
        p.horas, p.pct = f.horas, round(f.horas * 100 / p.horas_totales)
        p.informes, p.entregados, p.atrasados, p.sin_visita = f.informes, f.entregados, f.atrasados, f.sin_visita
        p.ultima = SimpleNamespace(fecha=f.visita_fecha, cumple=f.visita_cumple,
                                   observaciones=f.visita_observaciones) if f.visita_fecha else None
        practicas.append(p)
    return practicas


@requiere_rol(*TUTORIA)
def seguimiento(request):
    if request.method == 'POST':
        return procesar(request, {'visita': _visita})
    return render(request, 'tutoria/seguimiento.html', {'practicas': en_curso(request), 'hoy': hoy()})
