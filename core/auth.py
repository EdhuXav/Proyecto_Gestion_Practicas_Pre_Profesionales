import secrets
from datetime import timedelta
from functools import wraps

from django.db import ProgrammingError, connection
from django.shortcuts import redirect, render
from django.utils import timezone

from .models import Sesion
from .utils import COOKIE_PERIODO, es_solo_lectura, falta_esquema, periodo_seleccionado

SESSION_COOKIE = 'paepp_session'
SESSION_DAYS = 1


def _client_ip(request):
    forwarded = request.META.get('HTTP_X_FORWARDED_FOR')
    if forwarded:
        return forwarded.split(',')[0].strip()
    return request.META.get('REMOTE_ADDR')


def crear_sesion(request, usuario):
    """Crea una sesion en BD, registra en bitacora y devuelve el token."""
    token = secrets.token_hex(32)  # 64 chars
    ahora = timezone.now()
    expira = ahora + timedelta(days=SESSION_DAYS)
    Sesion.objects.create(
        token=token,
        usuario=usuario,
        creada_en=ahora,
        expira_en=expira,
    )
    registrar_bitacora(
        usuario_id=usuario.id,
        accion='LOGIN',
        entidad='sesion',
        entidad_id=usuario.id,
        detalle=f"Inicio de sesion ({usuario.rol}) desde {_client_ip(request) or 'ip-desconocida'}",
    )
    return token


def obtener_usuario_actual(request):
    """Devuelve el Usuario activo de la sesion actual o None."""
    token = request.COOKIES.get(SESSION_COOKIE)
    if not token:
        return None
    sesion = (
        Sesion.objects.select_related('usuario', 'usuario__carrera')
        .filter(token=token, expira_en__gt=timezone.now(), usuario__activo=True)
        .first()
    )
    if not sesion:
        return None
    return sesion.usuario


def cerrar_sesion(request):
    """Elimina la sesion en BD (si existe) y registra logout."""
    token = request.COOKIES.get(SESSION_COOKIE)
    if not token:
        return
    sesion = Sesion.objects.select_related('usuario').filter(token=token).first()
    if sesion:
        registrar_bitacora(
            usuario_id=sesion.usuario_id,
            accion='LOGOUT',
            entidad='sesion',
            entidad_id=sesion.usuario_id,
            detalle=f"Cierre de sesion desde {_client_ip(request) or 'ip-desconocida'}",
        )
        sesion.delete()


def establecer_cookie_sesion(response, token):
    response.set_cookie(
        SESSION_COOKIE,
        token,
        max_age=SESSION_DAYS * 24 * 60 * 60,
        httponly=True,
        samesite='Lax',
        secure=False,  # poner True en produccion con HTTPS
        path='/',
    )
    return response


def limpiar_cookie_sesion(response):
    response.delete_cookie(SESSION_COOKIE, path='/')
    response.delete_cookie(COOKIE_PERIODO, path='/')
    return response


def registrar_bitacora(usuario_id, accion, entidad, entidad_id=None, detalle=None):
    """Inserta un registro en bitacora. Usa SQL directo para no depender de managed."""
    with connection.cursor() as cursor:
        cursor.execute(
            """
            INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle, fecha)
            VALUES (%s, %s, %s, %s, %s, NOW())
            """,
            [usuario_id, accion, entidad, entidad_id, detalle],
        )


def dashboard_url_for_role(rol):
    if rol == 'administrador':
        return 'admin_usuarios'
    return 'inicio' if rol else 'login'


def requiere_rol(*roles, permite_solo_lectura=False):
    """Decorador: exige sesion valida y rol permitido. Si no, redirige al login.

    Si el período elegido es anterior (solo lectura) rechaza todo envío (POST), salvo en las
    vistas marcadas con permite_solo_lectura."""
    def decorator(view_func):
        @wraps(view_func)
        def _wrapped(request, *args, **kwargs):
            usuario = obtener_usuario_actual(request)
            if not usuario:
                return redirect('login')
            if roles and usuario.rol not in roles:
                return redirect(dashboard_url_for_role(usuario.rol))
            request.usuario_actual = usuario
            if (request.method not in ('GET', 'HEAD') and not permite_solo_lectura
                    and usuario.rol != 'administrador'
                    and es_solo_lectura(periodo_seleccionado(request))):
                query = request.GET.copy()
                query['bloqueado'] = '1'
                return redirect(f'{request.path}?{query.urlencode()}')
            try:
                return view_func(request, *args, **kwargs)
            except ProgrammingError as exc:
                if not falta_esquema(exc):
                    raise
                return render(request, 'falta_sql.html', status=503)
        return _wrapped
    return decorator
