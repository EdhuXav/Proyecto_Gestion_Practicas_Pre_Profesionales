from django.conf import settings
from django.urls import reverse

from .auth import dashboard_url_for_role, obtener_usuario_actual
from .menu import modulos
from .utils import es_solo_lectura, periodo_seleccionado, periodos_todos


def _version_estaticos():
    """Fecha del último cambio en CSS/JS: evita que el navegador use copias viejas."""
    base = settings.BASE_DIR / 'static'
    archivos = [*base.glob('css/*.css'), *base.glob('js/*.js')]
    return max((int(a.stat().st_mtime) for a in archivos), default=0)


def usuario_actual(request):
    # En core/context_processors.py
    usuario = getattr(request, 'usuario_actual', None) or obtener_usuario_actual(request)
    nombre = ''
    rol_label = ''
    inicial = ''
    if usuario:
        nombre = f"{usuario.nombres} {usuario.apellidos}".strip()
        rol_label = usuario.get_rol_display()
        inicial = (usuario.nombres[:1] or 'U').upper()
    return {
        'usuario_actual': usuario,
        'usuario_nombre': nombre,
        'usuario_rol_label': rol_label,
        'usuario_inicial': inicial,
        'menu': modulos(usuario.rol, request.path) if usuario else [],
        'version_estaticos': _version_estaticos(),
        'inicio_url': reverse(dashboard_url_for_role(usuario.rol if usuario else None)),
        # Se pasan funciones: solo consultan la BD si la plantilla las usa.
        'periodo_global': lambda: periodo_seleccionado(request),
        'periodos_globales': lambda: periodos_todos(request),
        'puede_elegir_periodo': bool(usuario) and usuario.rol != 'administrador',
        'solo_lectura': lambda: (bool(usuario) and usuario.rol != 'administrador'
                                 and es_solo_lectura(periodo_seleccionado(request))),
    }
