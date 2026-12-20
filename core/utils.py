"""Funciones de apoyo compartidas por las vistas (mensajes de BD, período elegido, correos)."""
from datetime import datetime

from django.conf import settings
from django.core.mail import send_mail
from django.utils import timezone

from .bd import a_modelo, filas, valor
from .models import Periodo


def msg_bd(exc, defecto='No se pudo completar la operación.'):
    """Devuelve el mensaje legible de un error de PostgreSQL (triggers, checks, etc.)."""
    raw = str(getattr(exc, '__cause__', None) or exc).split('\n')[0]
    raw = raw.replace('ERROR:', '').strip()
    low = raw.lower()
    if 'duplicate key' in low or 'unique constraint' in low:
        return 'Ya existe un registro con esos datos.'
    if 'violates check constraint' in low:
        return 'Los datos ingresados no cumplen las reglas del sistema.'
    if 'violates foreign key' in low:
        return 'El registro está relacionado con otros datos y no puede modificarse así.'
    return raw or defecto


def falta_esquema(exc):
    """True si faltan tablas, columnas o programables: aún no se ejecutaron los archivos de sql/."""
    return getattr(exc.__cause__, 'pgcode', None) in ('42P01', '42703', '42883')


# ---------------------------------------------------------------------
# Período elegido en la barra superior
# ---------------------------------------------------------------------
COOKIE_PERIODO = 'sigpp_periodo'


def es_solo_lectura(periodo):
    """Un período anterior (cerrado, o ya terminado y no activo) solo se consulta."""
    if not periodo:
        return False
    return periodo.estado == 'cerrado' or (periodo.estado != 'activo' and periodo.fecha_fin < hoy())


def periodos_todos(request):
    """Todos los períodos, del más reciente al más antiguo (una sola consulta por petición)."""
    if not hasattr(request, '_periodos'):
        request._periodos = [a_modelo(Periodo, f) for f in
                             filas('SELECT * FROM v_periodo ORDER BY fecha_inicio DESC, id DESC')]
    return request._periodos


def olvidar_periodos(request):
    """Obliga a releer los períodos (después de crearlos o modificarlos)."""
    if hasattr(request, '_periodos'):
        del request._periodos


def periodo_activo(request):
    """Período activo; si no hay, el más reciente."""
    todos = periodos_todos(request)
    return next((p for p in todos if p.estado == 'activo'), todos[0] if todos else None)


def periodo_seleccionado(request):
    """Período elegido por el usuario en la barra superior; por defecto, el activo."""
    usuario = getattr(request, 'usuario_actual', None)
    if usuario is None or usuario.rol != 'administrador':
        elegido = entero(request.COOKIES.get(COOKIE_PERIODO))
        for p in periodos_todos(request):
            if p.id == elegido:
                return p
    return periodo_activo(request)


def entero(valor, defecto=None):
    try:
        return int(valor)
    except (TypeError, ValueError):
        return defecto


def parse_fecha(valor):
    try:
        return datetime.strptime((valor or '').strip(), '%Y-%m-%d').date()
    except ValueError:
        return None


def hoy():
    return timezone.localdate()


def fmt_tamano(n):
    if n is None:
        return ''
    if n < 1024 * 1024:
        return f'{n / 1024:.0f} KB'
    return f'{n / 1024 / 1024:.2f} MB'


# ---------------------------------------------------------------------
# Notificaciones por correo (se registran en la tabla notificacion)
# ---------------------------------------------------------------------
def _enviar(correo, asunto, cuerpo):
    send_mail(asunto, cuerpo, settings.DEFAULT_FROM_EMAIL, [correo], fail_silently=False)


def notificar(usuario, evento, asunto, cuerpo, periodo_id=None):
    """Envía un correo al usuario y deja constancia (enviado o fallido) en la BD."""
    estado, error = 'enviado', None
    try:
        _enviar(usuario.correo, asunto, cuerpo)
    except Exception as exc:  # fallo SMTP u otro
        estado, error = 'fallido', str(exc)[:300] or 'Error al enviar el correo'
    valor('CALL sp_registrar_notificacion(%s, %s, %s, %s, %s, %s, %s, %s)',
          [usuario.id, usuario.correo, evento, asunto, cuerpo, estado, error, periodo_id])


def reenviar(notif):
    """Reintenta el envío de una notificación y actualiza su registro."""
    try:
        _enviar(notif.correo, notif.asunto, notif.cuerpo)
        notif.estado, notif.error = 'enviado', None
    except Exception as exc:
        notif.estado, notif.error = 'fallido', str(exc)[:300] or 'Error al enviar el correo'
    notif.reintentos = valor('CALL sp_reenviar_notificacion(%s, %s, %s, NULL)', [notif.id, notif.estado, notif.error])
    return notif
