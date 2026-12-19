"""Funciones de apoyo compartidas por las vistas (mensajes de BD, período elegido, correos)."""
from datetime import datetime, time

from django.conf import settings
from django.core.mail import send_mail
from django.db.models import Q
from django.utils import timezone

from .models import Notificacion, Periodo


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
    """True si faltan tablas o columnas: aún no se ejecutó sql/08_flujo_practicas_laborales.sql."""
    return getattr(exc.__cause__, 'sqlstate', None) in ('42P01', '42703')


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
        request._periodos = list(Periodo.objects.order_by('-fecha_inicio', '-id'))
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


def filtro_fechas_periodo(request, periodo, campo):
    """Filtro para registros sin período propio: pertenecen al período que empezó antes de su
    fecha, hasta que empieza el siguiente. El período activo llega siempre hasta hoy."""
    if not periodo:
        return Q()
    orden = sorted(periodos_todos(request), key=lambda p: (p.fecha_inicio, p.id))
    i = next(n for n, p in enumerate(orden) if p.id == periodo.id)
    filtro = Q()
    if i > 0:
        filtro &= Q(**{f'{campo}__gte': _inicio_dia(periodo.fecha_inicio)})
    if i < len(orden) - 1 and periodo.estado != 'activo':
        filtro &= Q(**{f'{campo}__lt': _inicio_dia(orden[i + 1].fecha_inicio)})
    return filtro


def _inicio_dia(fecha):
    return timezone.make_aware(datetime.combine(fecha, time.min))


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
    return Notificacion.objects.create(
        usuario=usuario, correo=usuario.correo, evento=evento[:120], asunto=asunto[:200],
        cuerpo=cuerpo, estado=estado, error=error, periodo_id=periodo_id,
    )


def reenviar(notif):
    """Reintenta el envío de una notificación y actualiza su registro."""
    try:
        _enviar(notif.correo, notif.asunto, notif.cuerpo)
        notif.estado, notif.error = 'enviado', None
    except Exception as exc:
        notif.estado, notif.error = 'fallido', str(exc)[:300] or 'Error al enviar el correo'
    notif.reintentos += 1
    notif.save(update_fields=['estado', 'error', 'reintentos'])
    return notif
