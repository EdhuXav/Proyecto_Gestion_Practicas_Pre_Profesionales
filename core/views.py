import csv

from django.contrib.auth.hashers import check_password, make_password
from django.db import IntegrityError, connection, transaction
from django.db.models import Count, Q
from django.http import HttpResponse
from django.shortcuts import redirect, render
from django.utils.http import url_has_allowed_host_and_scheme
from django.views.decorators.http import require_POST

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
from .models import Bitacora, Carrera, Facultad, Periodo, Practica, RequisitoCarrera, Usuario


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
            usuario = Usuario.objects.filter(correo__iexact=correo).first()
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

    carreras = Carrera.objects.select_related('facultad').order_by('facultad__nombre', 'nombre')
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
            try:
                carrera = Carrera.objects.get(pk=int(form['carrera_id']))
            except (ValueError, Carrera.DoesNotExist):
                errors.append('La carrera seleccionada no es válida.')

        if not errors:
            if Usuario.objects.filter(cedula=form['cedula']).exists():
                errors.append('Ya existe un usuario registrado con esa cédula.')
            if Usuario.objects.filter(correo__iexact=form['correo']).exists():
                errors.append('Ya existe un usuario registrado con ese correo.')

        if not errors:
            try:
                with transaction.atomic():
                    # Usa el procedimiento almacenado del modulo (sql/programables/05_procedimientos.sql).
                    # El SP inserta el usuario y registra en bitacora; los triggers validan/normalizan.
                    with connection.cursor() as cursor:
                        cursor.execute(
                            "CALL sp_registrar_estudiante(%s, %s, %s, %s, %s, %s, %s, %s, NULL)",
                            [
                                form['cedula'],
                                form['nombres'],
                                form['apellidos'],
                                form['correo'],
                                make_password(password),
                                carrera.id,
                                form['ciudad'],
                                form['sector'],
                            ],
                        )
                    usuario = Usuario.objects.get(cedula=form['cedula'])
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
                token = crear_sesion(request, usuario)
                response = redirect(dashboard_url_for_role(usuario.rol))
                establecer_cookie_sesion(response, token)
                return response

    return render(request, 'registro.html', {
        'errors': errors,
        'form': form,
        'carreras': carreras,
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
def _activar_periodo(periodo_id):
    """Activa un período con el procedimiento almacenado (cierra el que estaba activo)."""
    with connection.cursor() as cursor:
        cursor.execute('CALL sp_activar_periodo(%s)', [periodo_id])


def _cambiar_estado_periodo(periodo, nuevo_estado):
    if nuevo_estado == 'activo':
        _activar_periodo(periodo.id)
    else:
        periodo.estado = nuevo_estado
        periodo.save(update_fields=['estado'])
    periodo.estado = nuevo_estado


@requiere_rol('coordinador', permite_solo_lectura=True)
def coordinacion_periodos(request):
    error = None
    success = None

    if request.method == 'POST':
        action = (request.POST.get('action') or '').strip()

        if action in {'crear_periodo', 'editar_periodo'}:
            periodo_obj = None
            if action == 'editar_periodo':
                try:
                    periodo_obj = Periodo.objects.get(pk=int(request.POST.get('periodo_id') or 0))
                except (ValueError, Periodo.DoesNotExist):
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
                qs = Periodo.objects.filter(nombre__iexact=nombre)
                if periodo_obj:
                    qs = qs.exclude(pk=periodo_obj.pk)
                if qs.exists():
                    error = 'Ya existe un período con ese nombre.'

            if not error:
                try:
                    with transaction.atomic():
                        if action == 'crear_periodo':
                            periodo = Periodo.objects.create(
                                nombre=nombre,
                                fecha_inicio=fecha_inicio,
                                fecha_fin=fecha_fin,
                                estado='planificado' if estado == 'activo' else estado,
                            )
                            if estado == 'activo':
                                _activar_periodo(periodo.id)
                                periodo.estado = 'activo'
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='CREAR',
                                entidad='periodo',
                                entidad_id=periodo.id,
                                detalle=f'Período creado: {periodo.nombre} ({periodo.estado})',
                            )
                            success = f'Período "{periodo.nombre}" creado correctamente.'
                        else:
                            periodo_obj.nombre = nombre
                            periodo_obj.fecha_inicio = fecha_inicio
                            periodo_obj.fecha_fin = fecha_fin
                            periodo_obj.save(update_fields=['nombre', 'fecha_inicio', 'fecha_fin'])
                            if estado != periodo_obj.estado:
                                _cambiar_estado_periodo(periodo_obj, estado)
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='ACTUALIZAR',
                                entidad='periodo',
                                entidad_id=periodo_obj.id,
                                detalle=f'Período actualizado: {periodo_obj.nombre} ({periodo_obj.estado})',
                            )
                            success = f'Período "{periodo_obj.nombre}" actualizado correctamente.'
                except Exception as exc:
                    error = msg_bd(exc, 'No se pudo guardar el período.')

        elif action == 'cambiar_estado_periodo':
            try:
                periodo = Periodo.objects.get(pk=int(request.POST.get('periodo_id') or 0))
            except (ValueError, Periodo.DoesNotExist):
                periodo = None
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
                            _cambiar_estado_periodo(periodo, nuevo_estado)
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
    periodo_ids = [p.id for p in periodos]
    conteo = dict(Practica.objects.filter(periodo_id__in=periodo_ids).values_list('periodo_id').annotate(Count('id')))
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
            elif Facultad.objects.filter(nombre__iexact=nombre).exists():
                error = 'Ya existe una facultad con ese nombre.'
            else:
                facultad = Facultad.objects.create(nombre=nombre)
                registrar_bitacora(
                    usuario_id=request.usuario_actual.id,
                    accion='CREAR',
                    entidad='facultad',
                    entidad_id=facultad.id,
                    detalle=f'Facultad creada: {facultad.nombre}',
                )
                success = f'Facultad "{facultad.nombre}" creada correctamente.'

        elif action == 'crear_carrera':
            nombre = (request.POST.get('nombre_carrera') or '').strip()
            facultad_id = (request.POST.get('facultad_id') or '').strip()
            facultad = None
            if not nombre:
                error = 'El nombre de la carrera es obligatorio.'
            if not facultad_id:
                error = error or 'Selecciona una facultad.'
            else:
                try:
                    facultad = Facultad.objects.get(pk=int(facultad_id))
                except (ValueError, Facultad.DoesNotExist):
                    error = error or 'La facultad seleccionada no es válida.'
            requisitos, problema = _datos_requisito(request)
            error = error or problema

            if not error and facultad and Carrera.objects.filter(facultad=facultad, nombre__iexact=nombre).exists():
                error = 'Ya existe una carrera con ese nombre en la facultad seleccionada.'

            if not error and facultad:
                with transaction.atomic():
                    carrera = Carrera.objects.create(facultad=facultad, nombre=nombre, min_asignaturas=1)
                    RequisitoCarrera.objects.create(carrera=carrera, **requisitos)
                registrar_bitacora(
                    usuario_id=request.usuario_actual.id,
                    accion='CREAR',
                    entidad='carrera',
                    entidad_id=carrera.id,
                    detalle=f'Carrera creada: {carrera.nombre} ({facultad.nombre}, desde semestre {requisitos["semestre_minimo"]}, {requisitos["horas_totales"]} horas)',
                )
                success = f'Carrera "{carrera.nombre}" creada correctamente.'

        elif action == 'editar_carrera':
            carrera_id = (request.POST.get('carrera_id') or '').strip()
            nombre = (request.POST.get('nombre_carrera') or '').strip()
            facultad_id = (request.POST.get('facultad_id') or '').strip()
            carrera = facultad = None
            try:
                carrera = Carrera.objects.get(pk=int(carrera_id))
            except (ValueError, Carrera.DoesNotExist):
                error = 'La carrera seleccionada no existe.'
            if not nombre:
                error = error or 'El nombre de la carrera es obligatorio.'
            try:
                facultad = Facultad.objects.get(pk=int(facultad_id))
            except (ValueError, Facultad.DoesNotExist):
                error = error or 'La facultad seleccionada no es válida.'
            requisitos, problema = _datos_requisito(request)
            error = error or problema
            if not error and carrera and facultad and Carrera.objects.filter(facultad=facultad, nombre__iexact=nombre).exclude(pk=carrera.pk).exists():
                error = 'Ya existe otra carrera con ese nombre en la facultad seleccionada.'

            if not error and carrera and facultad:
                carrera.nombre = nombre
                carrera.facultad = facultad
                with transaction.atomic():
                    carrera.save(update_fields=['nombre', 'facultad'])
                    RequisitoCarrera.objects.update_or_create(carrera=carrera, defaults=requisitos)
                registrar_bitacora(
                    usuario_id=request.usuario_actual.id,
                    accion='ACTUALIZAR',
                    entidad='carrera',
                    entidad_id=carrera.id,
                    detalle=f'Carrera actualizada: {carrera.nombre} ({facultad.nombre}, desde semestre {requisitos["semestre_minimo"]}, {requisitos["horas_totales"]} horas)',
                )
                success = f'Carrera "{carrera.nombre}" actualizada correctamente.'

        else:
            error = 'Acción no válida.'

    # Una consulta por listado; se materializan para reutilizar en template sin reconsultar.
    carreras = list(
        Carrera.objects.select_related('facultad', 'requisito').order_by('facultad__nombre', 'nombre')
    )
    for c in carreras:
        c.req = c.requisito if hasattr(c, 'requisito') else RequisitoCarrera()
    facultades = list(Facultad.objects.only('id', 'nombre').order_by('nombre'))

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
                try:
                    usuario_obj = Usuario.objects.get(pk=int(usuario_id))
                except (ValueError, Usuario.DoesNotExist):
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
                    try:
                        carrera = Carrera.objects.get(pk=int(carrera_id))
                    except (ValueError, Carrera.DoesNotExist):
                        error = 'La carrera seleccionada no es válida.'
                if not ciudad:
                    error = error or 'La ciudad es obligatoria para estudiantes.'
                if not sector:
                    error = error or 'El sector es obligatorio para estudiantes.'

            if not error:
                cedula_qs = Usuario.objects.filter(cedula=cedula)
                correo_qs = Usuario.objects.filter(correo__iexact=correo)
                if usuario_obj:
                    cedula_qs = cedula_qs.exclude(pk=usuario_obj.pk)
                    correo_qs = correo_qs.exclude(pk=usuario_obj.pk)
                if cedula_qs.exists():
                    error = 'Ya existe un usuario con esa cédula.'
                elif correo_qs.exists():
                    error = 'Ya existe un usuario con ese correo.'

            if not error:
                try:
                    with transaction.atomic():
                        if action == 'crear_usuario':
                            usuario = Usuario.objects.create(
                                cedula=cedula,
                                nombres=nombres,
                                apellidos=apellidos,
                                correo=correo,
                                password_hash=make_password(password),
                                rol=rol,
                                carrera=carrera if rol == 'estudiante' else None,
                                ciudad=ciudad if rol == 'estudiante' else None,
                                sector=sector if rol == 'estudiante' else None,
                                activo=True,
                            )
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='CREAR',
                                entidad='usuario',
                                entidad_id=usuario.id,
                                detalle=f'Usuario creado: {usuario.nombres} {usuario.apellidos} ({usuario.rol})',
                            )
                            success = f'Usuario "{usuario.nombres} {usuario.apellidos}" creado correctamente.'
                        else:
                            usuario = usuario_obj
                            usuario.cedula = cedula
                            usuario.nombres = nombres
                            usuario.apellidos = apellidos
                            usuario.correo = correo
                            usuario.rol = rol
                            usuario.carrera = carrera if rol == 'estudiante' else None
                            usuario.ciudad = ciudad if rol == 'estudiante' else None
                            usuario.sector = sector if rol == 'estudiante' else None
                            campos = ['cedula', 'nombres', 'apellidos', 'correo', 'rol', 'carrera', 'ciudad', 'sector']
                            if password:
                                usuario.password_hash = make_password(password)
                                campos.append('password_hash')
                            usuario.save(update_fields=campos)
                            registrar_bitacora(
                                usuario_id=request.usuario_actual.id,
                                accion='ACTUALIZAR',
                                entidad='usuario',
                                entidad_id=usuario.id,
                                detalle=f'Usuario actualizado: {usuario.nombres} {usuario.apellidos} ({usuario.rol})',
                            )
                            success = f'Usuario "{usuario.nombres} {usuario.apellidos}" actualizado correctamente.'
                except Exception as exc:
                    raw = str(getattr(exc, '__cause__', exc)).split('\n')[0].replace('ERROR:', '').strip()
                    if 'usuario_rol_check' in raw:
                        raw = 'falta ejecutar sql/08_flujo_practicas_laborales.sql para habilitar este rol.'
                    error = f'No se pudo guardar el usuario: {raw}' if raw else 'No se pudo guardar el usuario.'

        elif action == 'toggle_activo':
            usuario_id = (request.POST.get('usuario_id') or '').strip()
            try:
                usuario = Usuario.objects.get(pk=int(usuario_id))
            except (ValueError, Usuario.DoesNotExist):
                usuario = None
                error = 'El usuario seleccionado no existe.'

            if usuario:
                if usuario.id == request.usuario_actual.id:
                    error = 'No puedes desactivar tu propia cuenta.'
                else:
                    usuario.activo = not usuario.activo
                    usuario.save(update_fields=['activo'])
                    estado = 'activada' if usuario.activo else 'desactivada'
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

    usuarios_qs = Usuario.objects.select_related('carrera', 'carrera__facultad').order_by('-creado_en', 'apellidos', 'nombres')
    if q:
        usuarios_qs = usuarios_qs.filter(
            Q(nombres__icontains=q) | Q(apellidos__icontains=q) | Q(cedula__icontains=q) | Q(correo__icontains=q)
        )
    if rol in dict(Usuario.ROLES):
        usuarios_qs = usuarios_qs.filter(rol=rol)
    if estado == 'activo':
        usuarios_qs = usuarios_qs.filter(activo=True)
    elif estado == 'inactivo':
        usuarios_qs = usuarios_qs.filter(activo=False)

    # Se materializa una sola vez para no reconsultar al renderizar/contar en template.
    usuarios = list(usuarios_qs)
    total_activos = sum(1 for u in usuarios if u.activo)
    total_inactivos = len(usuarios) - total_activos

    carreras = list(
        Carrera.objects.select_related('facultad')
        .only('id', 'nombre', 'facultad__id', 'facultad__nombre')
        .order_by('facultad__nombre', 'nombre')
    )

    return render(request, 'admin/usuarios.html', {
        'usuarios': usuarios,
        'roles': Usuario.ROLES,
        'carreras': carreras,
        'q': q,
        'rol_filtro': rol,
        'estado_filtro': estado,
        'total_activos': total_activos,
        'total_inactivos': total_inactivos,
        'error': error,
        'success': success,
    })


def _filtrar_bitacora(request):
    q = (request.GET.get('q') or '').strip()
    accion = (request.GET.get('accion') or '').strip()
    entidad = (request.GET.get('entidad') or '').strip()

    registros = Bitacora.objects.select_related('usuario').order_by('-fecha', '-id')
    if q:
        registros = registros.filter(
            Q(usuario__nombres__icontains=q)
            | Q(usuario__apellidos__icontains=q)
            | Q(usuario__correo__icontains=q)
            | Q(accion__icontains=q)
            | Q(entidad__icontains=q)
            | Q(detalle__icontains=q)
        )
    if accion:
        registros = registros.filter(accion__iexact=accion)
    if entidad:
        registros = registros.filter(entidad__iexact=entidad)
    return registros, q, accion, entidad


@requiere_rol('administrador')
def admin_bitacora(request):
    registros, q, accion, entidad = _filtrar_bitacora(request)
    # Una sola consulta (LIMIT 100) y una sola materialización.
    registros = list(registros[:100])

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
    registros, q, accion, entidad = _filtrar_bitacora(request)
    response = HttpResponse(content_type='text/csv; charset=utf-8-sig')
    response['Content-Disposition'] = 'attachment; filename="auditoria_sistema.csv"'
    # BOM for Excel + utf-8
    response.write('\ufeff')
    writer = csv.writer(response)
    writer.writerow(['Fecha', 'Usuario', 'Correo', 'Acción', 'Entidad', 'Entidad ID', 'Detalle'])
    for r in registros[:5000]:
        usuario = ''
        correo = ''
        if r.usuario:
            usuario = f"{r.usuario.nombres} {r.usuario.apellidos}".strip()
            correo = r.usuario.correo or ''
        fecha = r.fecha.strftime('%d/%m/%Y %H:%M:%S') if r.fecha else ''
        writer.writerow([fecha, usuario, correo, r.accion, r.entidad, r.entidad_id or '', r.detalle or ''])
    return response
