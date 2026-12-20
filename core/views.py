"""Inicio de sesión, registro, períodos y administración.

No usa el ORM: lee con vistas y funciones y escribe con procedimientos (sql/programables).
Los modelos solo sirven de contenedor: a_modelo los carga sin consultar la base."""
import csv

from django.contrib.auth.hashers import check_password, make_password
from django.db import IntegrityError, transaction
from django.http import HttpResponse
from django.shortcuts import redirect, render
from django.utils import timezone
from django.utils.http import url_has_allowed_host_and_scheme
from django.views.decorators.http import require_POST

from .bd import a_modelo, fila, filas, valor
from .utils import (
    COOKIE_PERIODO, entero, hoy, msg_bd, olvidar_periodos, parse_fecha, periodo_activo, periodos_todos,
)
from .auth import (
    cerrar_sesion,
    crear_sesion,
    dashboard_url_for_role,
    establecer_cookie_sesion,
    limpiar_cookie_sesion,
    obtener_usuario_actual,
    registrar_bitacora,
    requiere_rol,
)
from .models import Bitacora, Carrera, RequisitoCarrera, Usuario
from .views_comunes import _celda


def _por_id(vista, pk):
    """Fila de una vista por su id (texto del formulario) o None."""
    pk = entero(pk)
    return fila(f'SELECT * FROM {vista} WHERE id = %s', [pk]) if pk else None


def _carreras():
    return [a_modelo(Carrera, f) for f in
            filas('SELECT id, nombre, facultad_id, facultad__nombre FROM v_carrera_detalle ORDER BY facultad__nombre, nombre, id')]


def landing(request):
    """Página pública de presentación. Muestra el período activo si la base responde."""
    try:
        periodo = periodo_activo(request)
    except Exception:  # La portada no debe caerse si la base no está disponible.
        periodo = None
    return render(request, 'landing.html', {
        'periodo': periodo,
        'sesion': obtener_usuario_actual(request),
    })


def login(request):
    # Si ya hay sesion valida, redirige al dashboard de su rol.
    actual = obtener_usuario_actual(request)
    if actual:
        return redirect(dashboard_url_for_role(actual.rol))

    error = None
    correo = ''

    if request.method == 'POST':
        correo = (request.POST.get('correo') or '').strip().lower()
        password = request.POST.get('password') or ''

        if not correo or not password:
            error = 'Ingresa tu correo institucional y contraseña.'
        else:
            usuario = fila('SELECT * FROM fn_usuario_acceso(%s)', [correo])
            if not usuario or not usuario.activo or not check_password(password, usuario.password_hash):
                error = 'Credenciales incorrectas. Verifica tu correo y contraseña e inténtalo de nuevo.'
            else:
                token = crear_sesion(request, usuario)
                response = redirect(dashboard_url_for_role(usuario.rol))
                establecer_cookie_sesion(response, token)
                return response

    return render(request, 'index.html', {
        'error': error,
        'correo': correo,
    })


def registro(request):
    # Si ya hay sesion valida, redirige.
    actual = obtener_usuario_actual(request)
    if actual:
        return redirect(dashboard_url_for_role(actual.rol))

    errors = []
    form = {
        'cedula': '',
        'nombres': '',
        'apellidos': '',
        'correo': '',
        'carrera_id': '',
        'ciudad': '',
        'sector': '',
    }

    if request.method == 'POST':
        form['cedula'] = (request.POST.get('cedula') or '').strip()
        form['nombres'] = (request.POST.get('nombres') or '').strip()
        form['apellidos'] = (request.POST.get('apellidos') or '').strip()
        form['correo'] = (request.POST.get('correo') or '').strip().lower()
        form['carrera_id'] = (request.POST.get('carrera_id') or '').strip()
        form['ciudad'] = (request.POST.get('ciudad') or '').strip()
        form['sector'] = (request.POST.get('sector') or '').strip()
        password = request.POST.get('password') or ''
        password2 = request.POST.get('password2') or ''

        if not form['cedula'] or not form['cedula'].isdigit() or len(form['cedula']) != 10:
            errors.append('La cédula debe tener exactamente 10 dígitos.')
        if not form['nombres']:
            errors.append('Los nombres son obligatorios.')
        if not form['apellidos']:
            errors.append('Los apellidos son obligatorios.')
        if not form['correo'] or '@' not in form['correo']:
            errors.append('Ingresa un correo institucional válido.')
        if not form['ciudad']:
            errors.append('La ciudad es obligatoria.')
        if not form['sector']:
            errors.append('El sector es obligatorio.')
        if len(password) < 8:
            errors.append('La contraseña debe tener al menos 8 caracteres.')
        if password != password2:
            errors.append('Las contraseñas no coinciden.')

        carrera = None
        if not form['carrera_id']:
            errors.append('Selecciona una carrera.')
        else:
            carrera = _por_id('v_carrera', form['carrera_id'])
            if not carrera:
                errors.append('La carrera seleccionada no es válida.')

        if not errors:
            if valor('SELECT count(*) FROM v_usuario WHERE cedula = %s', [form['cedula']]):
                errors.append('Ya existe un usuario registrado con esa cédula.')
            if valor('SELECT count(*) FROM v_usuario WHERE lower(correo) = lower(%s)', [form['correo']]):
                errors.append('Ya existe un usuario registrado con ese correo.')

        if not errors:
            try:
                with transaction.atomic():
                    # Usa el procedimiento almacenado del modulo (sql/programables/05_procedimientos.sql).
                    # El SP inserta el usuario y registra en bitacora; los triggers validan/normalizan.
                    usuario_id = valor('CALL sp_registrar_estudiante(%s, %s, %s, %s, %s, %s, %s, %s, NULL)', [
                        form['cedula'], form['nombres'], form['apellidos'], form['correo'], make_password(password),
                        carrera.id, form['ciudad'], form['sector'],
                    ])
                    # sp_registrar_estudiante ya inserta el registro en bitacora.
            except IntegrityError as exc:
                # Captura violaciones de constraints/triggers (cedula invalida, duplicados, etc.)
                raw = str(getattr(exc, '__cause__', exc))
                msg = raw.split('\n')[0]
                low = msg.lower()
                if 'cédula' in low or 'cedula' in low:
                    errors.append('No se pudo registrar: ' + msg.replace('ERROR:', '').strip())
                elif 'correo' in low or 'usuario_correo' in low:
                    errors.append('Ya existe un usuario registrado con ese correo.')
                elif 'usuario_cedula' in low:
                    errors.append('Ya existe un usuario registrado con esa cédula.')
                else:
                    errors.append('No se pudo completar el registro. Verifica los datos e inténtalo de nuevo.')
            except Exception as exc:
                raw = str(getattr(exc, '__cause__', exc))
                msg = raw.split('\n')[0].replace('ERROR:', '').strip()
                if msg:
                    errors.append('No se pudo registrar: ' + msg)
                else:
                    errors.append('No se pudo completar el registro. Inténtalo de nuevo.')
            else:
                # Auto-login tras registro exitoso
                usuario = Usuario(id=usuario_id, rol='estudiante')
                token = crear_sesion(request, usuario)
                response = redirect(dashboard_url_for_role(usuario.rol))
                establecer_cookie_sesion(response, token)
                return response

    return render(request, 'registro.html', {
        'errors': errors,
        'form': form,
        'carreras': _carreras(),
    })


def logout(request):
    cerrar_sesion(request)
    response = redirect('login')
    limpiar_cookie_sesion(response)
    return response


@require_POST
@requiere_rol(permite_solo_lectura=True)
def elegir_periodo(request):
    """Guarda el período elegido en la barra superior y vuelve a la página en la que estaba."""
    destino = request.POST.get('volver') or ''
    if not destino.startswith('/') or not url_has_allowed_host_and_scheme(
            destino, allowed_hosts={request.get_host()}, require_https=request.is_secure()):
        destino = dashboard_url_for_role(request.usuario_actual.rol)
    response = redirect(destino)
    elegido = entero(request.POST.get('periodo_id'))
    activo = periodo_activo(request)
    if activo and elegido == activo.id:
        # Sin cookie se usa siempre el activo, aunque más adelante se active otro.
        response.delete_cookie(COOKIE_PERIODO, path='/')
    elif any(p.id == elegido for p in periodos_todos(request)):
        response.set_cookie(COOKIE_PERIODO, str(elegido), httponly=True, samesite='Lax', path='/')
    return response


# --- Períodos (el resto de la coordinación está en views_coordinacion.py) ---
@requiere_rol('coordinador', permite_solo_lectura=True)
def coordinacion_periodos(request):
    error = None
    success = None

    if request.method == 'POST':
        action = (request.POST.get('action') or '').strip()

        if action in {'crear_periodo', 'editar_periodo'}:
            periodo_obj = None
            if action == 'editar_periodo':
                periodo_obj = _por_id('v_periodo', request.POST.get('periodo_id'))
                if not periodo_obj:
                    error = 'El período seleccionado no existe.'
                if periodo_obj and periodo_obj.estado == 'cerrado':
                    error = 'El período está cerrado: solo se puede consultar.'

            nombre = (request.POST.get('nombre') or '').strip()
            fecha_inicio = parse_fecha(request.POST.get('fecha_inicio'))
            fecha_fin = parse_fecha(request.POST.get('fecha_fin'))
            estado = (request.POST.get('estado') or 'planificado').strip().lower()
            estados_validos = {'planificado', 'activo', 'cerrado'}

            if not error and not nombre:
                error = 'El nombre del período es obligatorio.'
            elif not error and not fecha_inicio:
                error = 'La fecha de inicio es obligatoria.'
            elif not error and not fecha_fin:
                error = 'La fecha de fin es obligatoria.'
            elif not error and fecha_inicio > fecha_fin:
                error = 'La fecha de inicio debe ser anterior o igual a la fecha de fin.'
            elif not error and estado not in estados_validos:
                error = 'El estado seleccionado no es válido.'

            if not error:
                if valor('SELECT count(*) FROM v_periodo WHERE lower(nombre) = lower(%s) AND id IS DISTINCT FROM %s',
                         [nombre, periodo_obj.id if periodo_obj else None]):
                    error = 'Ya existe un período con ese nombre.'

            if not error:
                try:
                    with transaction.atomic():
                        if action == 'crear_periodo':
                            periodo_id = valor('CALL sp_crear_periodo(%s, %s, %s, %s, NULL)',
                                               [nombre, fecha_inicio, fecha_fin, estado])
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='CREAR',
                                entidad='periodo',
                                entidad_id=periodo_id,
                                detalle=f'Período creado: {nombre} ({estado})',
                            )
                            success = f'Período "{nombre}" creado correctamente.'
                        else:
                            valor('CALL sp_actualizar_periodo(%s, %s, %s, %s, %s)',
                                  [periodo_obj.id, nombre, fecha_inicio, fecha_fin, estado])
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='ACTUALIZAR',
                                entidad='periodo',
                                entidad_id=periodo_obj.id,
                                detalle=f'Período actualizado: {nombre} ({estado})',
                            )
                            success = f'Período "{nombre}" actualizado correctamente.'
                except Exception as exc:
                    error = msg_bd(exc, 'No se pudo guardar el período.')

        elif action == 'cambiar_estado_periodo':
            periodo = _por_id('v_periodo', request.POST.get('periodo_id'))
            if not periodo:
                error = 'El período seleccionado no existe.'
            if periodo:
                nuevo_estado = (request.POST.get('nuevo_estado') or '').strip().lower()
                if nuevo_estado not in {'planificado', 'activo', 'cerrado'}:
                    error = 'El estado solicitado no es válido.'
                elif periodo.estado == 'cerrado' and (nuevo_estado != 'planificado' or periodo.fecha_fin < hoy()):
                    error = 'El período está cerrado: solo se puede consultar.'
                else:
                    try:
                        with transaction.atomic():
                            valor('CALL sp_cambiar_estado_periodo(%s, %s)', [periodo.id, nuevo_estado])
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='ACTUALIZAR',
                                entidad='periodo',
                                entidad_id=periodo.id,
                                detalle=f'Estado de período cambiado a "{nuevo_estado}": {periodo.nombre}',
                            )
                        success = (f'Período "{periodo.nombre}" reabierto como planificado. Actívalo para trabajar en él.'
                                   if nuevo_estado == 'planificado'
                                   else f'Período "{periodo.nombre}" marcado como {nuevo_estado}.')
                    except Exception as exc:
                        error = msg_bd(exc, 'No se pudo cambiar el estado del período.')
        else:
            error = 'Acción no válida.'

    olvidar_periodos(request)
    periodos = periodos_todos(request)
    conteo = {f.periodo_id: f.estudiantes for f in filas('SELECT * FROM fn_practicas_por_periodo()')}
    for p in periodos:
        p.estudiantes_count = conteo.get(p.id, 0)
        p.reabrible = p.estado == 'cerrado' and p.fecha_fin >= hoy()

    return render(request, 'coordinacion/periodos.html', {
        'periodos': periodos,
        'error': error,
        'success': success,
    })


# --- Admin ---
def _datos_requisito(request):
    """(requisitos, error) que debe cumplir un estudiante de la carrera para hacer prácticas."""
    semestre, horas = entero(request.POST.get('semestre_minimo'), 0), entero(request.POST.get('horas_totales'), 0)
    asignatura = (request.POST.get('asignatura') or '').strip()
    error = None
    if not 1 <= semestre <= 12:
        error = 'El semestre mínimo debe estar entre 1 y 12.'
    elif not asignatura:
        error = 'La asignatura requerida es obligatoria.'
    elif not 1 <= horas <= 2000:
        error = 'El total de horas debe estar entre 1 y 2000.'
    return {'siglas': (request.POST.get('siglas') or '').strip()[:15], 'semestre_minimo': semestre,
            'asignatura': asignatura[:120], 'horas_totales': horas}, error


@requiere_rol('administrador')
def admin_carreras(request):
    error = None
    success = None

    if request.method == 'POST':
        action = (request.POST.get('action') or '').strip()

        if action == 'crear_facultad':
            nombre = (request.POST.get('nombre_facultad') or '').strip()
            if not nombre:
                error = 'El nombre de la facultad es obligatorio.'
            elif valor('SELECT count(*) FROM v_facultad WHERE lower(nombre) = lower(%s)', [nombre]):
                error = 'Ya existe una facultad con ese nombre.'
            else:
                facultad_id = valor('CALL sp_crear_facultad(%s, NULL)', [nombre])
                registrar_bitacora(
                    usuario_id=request.usuario_actual.id,
                    accion='CREAR',
                    entidad='facultad',
                    entidad_id=facultad_id,
                    detalle=f'Facultad creada: {nombre}',
                )
                success = f'Facultad "{nombre}" creada correctamente.'

        elif action == 'crear_carrera':
            nombre = (request.POST.get('nombre_carrera') or '').strip()
            facultad_id = (request.POST.get('facultad_id') or '').strip()
            facultad = None
            if not nombre:
                error = 'El nombre de la carrera es obligatorio.'
            if not facultad_id:
                error = error or 'Selecciona una facultad.'
            else:
                facultad = _por_id('v_facultad', facultad_id)
                if not facultad:
                    error = error or 'La facultad seleccionada no es válida.'
            requisitos, problema = _datos_requisito(request)
            error = error or problema

            if not error and valor(
                    'SELECT count(*) FROM v_carrera_detalle WHERE facultad_id = %s AND lower(nombre) = lower(%s)',
                    [facultad.id, nombre]):
                error = 'Ya existe una carrera con ese nombre en la facultad seleccionada.'

            if not error:
                carrera_id = valor('CALL sp_crear_carrera(%s, %s, %s, %s, %s, %s, NULL)',
                                   [facultad.id, nombre, *requisitos.values()])
                registrar_bitacora(
                    usuario_id=request.usuario_actual.id,
                    accion='CREAR',
                    entidad='carrera',
                    entidad_id=carrera_id,
                    detalle=f'Carrera creada: {nombre} ({facultad.nombre}, desde semestre {requisitos["semestre_minimo"]}, {requisitos["horas_totales"]} horas)',
                )
                success = f'Carrera "{nombre}" creada correctamente.'

        elif action == 'editar_carrera':
            carrera_id = (request.POST.get('carrera_id') or '').strip()
            nombre = (request.POST.get('nombre_carrera') or '').strip()
            facultad_id = (request.POST.get('facultad_id') or '').strip()
            carrera, facultad = _por_id('v_carrera', carrera_id), _por_id('v_facultad', facultad_id)
            if not carrera:
                error = 'La carrera seleccionada no existe.'
            if not nombre:
                error = error or 'El nombre de la carrera es obligatorio.'
            if not facultad:
                error = error or 'La facultad seleccionada no es válida.'
            requisitos, problema = _datos_requisito(request)
            error = error or problema
            if not error and valor(
                    'SELECT count(*) FROM v_carrera_detalle WHERE facultad_id = %s AND lower(nombre) = lower(%s) AND id <> %s',
                    [facultad.id, nombre, carrera.id]):
                error = 'Ya existe otra carrera con ese nombre en la facultad seleccionada.'

            if not error:
                valor('CALL sp_actualizar_carrera(%s, %s, %s, %s, %s, %s, %s)',
                      [carrera.id, facultad.id, nombre, *requisitos.values()])
                registrar_bitacora(
                    usuario_id=request.usuario_actual.id,
                    accion='ACTUALIZAR',
                    entidad='carrera',
                    entidad_id=carrera.id,
                    detalle=f'Carrera actualizada: {nombre} ({facultad.nombre}, desde semestre {requisitos["semestre_minimo"]}, {requisitos["horas_totales"]} horas)',
                )
                success = f'Carrera "{nombre}" actualizada correctamente.'

        else:
            error = 'Acción no válida.'

    carreras = []
    for f in filas('SELECT * FROM v_carrera_detalle ORDER BY facultad__nombre, nombre, id'):
        c = a_modelo(Carrera, f)
        c.req = f if f.semestre_minimo is not None else RequisitoCarrera()
        carreras.append(c)
    facultades = filas('SELECT * FROM v_facultad ORDER BY nombre, id')

    return render(request, 'admin/carreras.html', {
        'facultades': facultades,
        'carreras': carreras,
        'error': error,
        'success': success,
    })


@requiere_rol('administrador')
def admin_usuarios(request):
    error = None
    success = None

    if request.method == 'POST':
        action = (request.POST.get('action') or '').strip()

        if action in {'crear_usuario', 'editar_usuario'}:
            usuario_id = (request.POST.get('usuario_id') or '').strip()
            cedula = (request.POST.get('cedula') or '').strip()
            nombres = (request.POST.get('nombres') or '').strip()
            apellidos = (request.POST.get('apellidos') or '').strip()
            correo = (request.POST.get('correo') or '').strip().lower()
            rol = (request.POST.get('rol') or '').strip()
            carrera_id = (request.POST.get('carrera_id') or '').strip()
            ciudad = (request.POST.get('ciudad') or '').strip()
            sector = (request.POST.get('sector') or '').strip()
            password = request.POST.get('password') or ''

            usuario_obj = None
            if action == 'editar_usuario':
                usuario_obj = _por_id('v_usuario', usuario_id)
                if not usuario_obj:
                    error = 'El usuario seleccionado no existe.'

            roles_validos = dict(Usuario.ROLES)
            if not error and (not cedula or not cedula.isdigit() or len(cedula) != 10):
                error = 'La cédula debe tener exactamente 10 dígitos.'
            elif not error and not nombres:
                error = 'Los nombres son obligatorios.'
            elif not error and not apellidos:
                error = 'Los apellidos son obligatorios.'
            elif not error and (not correo or '@' not in correo):
                error = 'Ingresa un correo válido.'
            elif not error and rol not in roles_validos:
                error = 'Selecciona un rol válido.'
            elif not error and action == 'crear_usuario' and len(password) < 8:
                error = 'La contraseña debe tener al menos 8 caracteres.'
            elif not error and action == 'editar_usuario' and password and len(password) < 8:
                error = 'La nueva contraseña debe tener al menos 8 caracteres.'

            carrera = None
            if not error and rol == 'estudiante':
                if not carrera_id:
                    error = 'Selecciona una carrera para el estudiante.'
                else:
                    carrera = _por_id('v_carrera', carrera_id)
                    if not carrera:
                        error = 'La carrera seleccionada no es válida.'
                if not ciudad:
                    error = error or 'La ciudad es obligatoria para estudiantes.'
                if not sector:
                    error = error or 'El sector es obligatorio para estudiantes.'

            if not error:
                excluir = usuario_obj.id if usuario_obj else None
                if valor('SELECT count(*) FROM v_usuario WHERE cedula = %s AND id IS DISTINCT FROM %s', [cedula, excluir]):
                    error = 'Ya existe un usuario con esa cédula.'
                elif valor('SELECT count(*) FROM v_usuario WHERE lower(correo) = lower(%s) AND id IS DISTINCT FROM %s',
                           [correo, excluir]):
                    error = 'Ya existe un usuario con ese correo.'

            if not error:
                # La carrera y la localidad solo se guardan en los estudiantes.
                datos = [carrera.id, ciudad, sector] if rol == 'estudiante' else [None, None, None]
                try:
                    with transaction.atomic():
                        if action == 'crear_usuario':
                            nuevo_id = valor('CALL sp_crear_usuario(%s, %s, %s, %s, %s, %s, %s, %s, %s, NULL)', [
                                cedula, nombres, apellidos, correo, make_password(password), rol, *datos])
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='CREAR',
                                entidad='usuario',
                                entidad_id=nuevo_id,
                                detalle=f'Usuario creado: {nombres} {apellidos} ({rol})',
                            )
                            success = f'Usuario "{nombres} {apellidos}" creado correctamente.'
                        else:
                            valor('CALL sp_actualizar_usuario(%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)', [
                                usuario_obj.id, cedula, nombres, apellidos, correo,
                                make_password(password) if password else None, rol, *datos])
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='ACTUALIZAR',
                                entidad='usuario',
                                entidad_id=usuario_obj.id,
                                detalle=f'Usuario actualizado: {nombres} {apellidos} ({rol})',
                            )
                            success = f'Usuario "{nombres} {apellidos}" actualizado correctamente.'
                except Exception as exc:
                    raw = str(getattr(exc, '__cause__', exc)).split('\n')[0].replace('ERROR:', '').strip()
                    if 'usuario_rol_check' in raw:
                        raw = 'la base de datos no admite este rol: revisa que se haya instalado con sql/schema.sql.'
                    error = f'No se pudo guardar el usuario: {raw}' if raw else 'No se pudo guardar el usuario.'

        elif action == 'toggle_activo':
            usuario = _por_id('v_usuario', request.POST.get('usuario_id'))
            if not usuario:
                error = 'El usuario seleccionado no existe.'

            if usuario:
                if usuario.id == request.usuario_actual.id:
                    error = 'No puedes desactivar tu propia cuenta.'
                else:
                    activo = valor('CALL sp_cambiar_estado_usuario(%s, NULL)', [usuario.id])
                    estado = 'activada' if activo else 'desactivada'
                    registrar_bitacora(
                        usuario_id=request.usuario_actual.id,
                        accion='ACTUALIZAR',
                        entidad='usuario',
                        entidad_id=usuario.id,
                        detalle=f'Cuenta {estado}: {usuario.nombres} {usuario.apellidos} ({usuario.correo})',
                    )
                    success = f'Cuenta {estado}: {usuario.nombres} {usuario.apellidos}.'
        else:
            error = 'Acción no válida.'

    q = (request.GET.get('q') or '').strip()
    rol = (request.GET.get('rol') or '').strip()
    estado = (request.GET.get('estado') or '').strip()

    usuarios = [a_modelo(Usuario, f) for f in filas(
        'SELECT * FROM fn_buscar_usuarios(%s, %s, %s) ORDER BY creado_en DESC, apellidos, nombres, id',
        [q, rol if rol in dict(Usuario.ROLES) else None, {'activo': True, 'inactivo': False}.get(estado)])]
    total_activos = sum(1 for u in usuarios if u.activo)
    total_inactivos = len(usuarios) - total_activos

    return render(request, 'admin/usuarios.html', {
        'usuarios': usuarios,
        'roles': Usuario.ROLES,
        'carreras': _carreras(),
        'q': q,
        'rol_filtro': rol,
        'estado_filtro': estado,
        'total_activos': total_activos,
        'total_inactivos': total_inactivos,
        'error': error,
        'success': success,
    })


def _filtrar_bitacora(request, limite):
    q = (request.GET.get('q') or '').strip()
    accion = (request.GET.get('accion') or '').strip()
    entidad = (request.GET.get('entidad') or '').strip()

    registros = [a_modelo(Bitacora, f) for f in
                 filas('SELECT * FROM fn_buscar_bitacora(%s, %s, %s) ORDER BY fecha DESC, id DESC LIMIT %s',
                       [q, accion, entidad, limite])]
    return registros, q, accion, entidad


@requiere_rol('administrador')
def admin_bitacora(request):
    registros, q, accion, entidad = _filtrar_bitacora(request, 100)

    # Evita 2 viajes extra a Supabase: se obtienen de la página actual.
    acciones = sorted({(r.accion or '').strip() for r in registros if (r.accion or '').strip()})
    entidades = sorted({(r.entidad or '').strip() for r in registros if (r.entidad or '').strip()})

    return render(request, 'admin/bitacora.html', {
        'registros': registros,
        'acciones': acciones,
        'entidades': entidades,
        'q': q,
        'accion_filtro': accion,
        'entidad_filtro': entidad,
        'total_mostrados': len(registros),
    })


@requiere_rol('administrador')
def admin_bitacora_exportar(request):
    registros = _filtrar_bitacora(request, 5000)[0]
    response = HttpResponse('\ufeff', content_type='text/csv; charset=utf-8')  # la marca inicial es para Excel
    response['Content-Disposition'] = 'attachment; filename="auditoria_sistema.csv"'
    writer = csv.writer(response)
    writer.writerow(['Fecha', 'Usuario', 'Correo', 'Acción', 'Entidad', 'Entidad ID', 'Detalle'])
    for r in registros:
        usuario = ''
        correo = ''
        if r.usuario:
            usuario = f"{r.usuario.nombres} {r.usuario.apellidos}".strip()
            correo = r.usuario.correo or ''
        fecha = timezone.localtime(r.fecha).strftime('%d/%m/%Y %H:%M:%S') if r.fecha else ''
        writer.writerow([_celda(x) for x in (fecha, usuario, correo, r.accion, r.entidad, r.entidad_id or '', r.detalle or '')])
    return response
