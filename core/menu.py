"""Módulos de cada rol: alimentan el menú lateral, la página de inicio y los encabezados."""
from django.urls import reverse

ICONOS = {
    'inicio': '<path d="M3 11l9-8 9 8"/><path d="M5 10v10h5v-6h4v6h5V10"/>',
    'calendario': '<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M3 10h18M8 3v4M16 3v4M9 15l2 2 4-4"/>',
    'lista': '<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>',
    'usuarios': '<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c0-3.5 2.8-6 6.5-6s6.5 2.5 6.5 6M16 4.5a3.5 3.5 0 0 1 0 7M18 14.5c2 .6 3.5 2.6 3.5 5.5"/>',
    'usuario': '<circle cx="12" cy="8" r="4"/><path d="M4 21c0-4 3.5-7 8-7s8 3 8 7"/>',
    'empresa': '<path d="M4 21V5a1 1 0 0 1 1-1h9a1 1 0 0 1 1 1v16M15 10h4a1 1 0 0 1 1 1v10M2 21h20M8 8h3M8 12h3M8 16h3"/>',
    'convenio': '<path d="M4 12l4-4 4 2 4-3 4 4-8 8z"/>',
    'documento': '<path d="M6 2h8l5 5v15H6z"/><path d="M14 2v5h5M9 13h7M9 17h7"/>',
    'revisar': '<circle cx="12" cy="12" r="9"/><path d="M8 12.5l3 3 5-6"/>',
    'memo': '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 7l9 6 9-6"/>',
    'tabla': '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 10h18M3 15h18M9 4v16"/>',
    'ojo': '<path d="M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
    'alerta': '<path d="M12 3l10 18H2z"/><path d="M12 10v5M12 18h.01"/>',
    'editar': '<path d="M11 4H5a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2h13a2 2 0 0 0 2-2v-6"/><path d="M18.5 2.5a2.1 2.1 0 0 1 3 3L12 15l-4 1 1-4z"/>',
    'campana': '<path d="M6 8a6 6 0 0 1 12 0c0 7 3 8 3 8H3s3-1 3-8M10 20a2 2 0 0 0 4 0"/>',
    'maletin': '<rect x="3" y="7" width="18" height="13" rx="2"/><path d="M9 7V5a2 2 0 0 1 2-2h2a2 2 0 0 1 2 2v2M3 13h18"/>',
    'carpeta': '<path d="M3 6a1 1 0 0 1 1-1h5l2 3h9a1 1 0 0 1 1 1v10H3z"/>',
    'carrera': '<path d="M2 9l10-5 10 5-10 5z"/><path d="M6 11.5V16c3 2.5 9 2.5 12 0v-4.5"/>',
}

INICIO = ('inicio', 'Inicio', 'inicio', '')
CONVENIOS = ('convenios', 'Convenios', 'convenio', 'Vigencia, tipo y cupos de cada convenio')
MATRIZ = ('matriz', 'Matriz de prácticas', 'tabla', 'Matriz generada con los datos de cada expediente')
IMPREVISTOS = ('imprevistos', 'Imprevistos', 'alerta', 'Novedades que interrumpen las prácticas')
TUTORIA = [
    INICIO, ('empresas', 'Empresas', 'empresa', 'Lugares de práctica y departamentos de la universidad'), CONVENIOS,
    ('tutores', 'Tutores laborales', 'usuario', 'Responsables del estudiante en cada empresa'),
    ('estudiantes', 'Asignación de estudiantes', 'usuarios', 'Preferencias y asignación del lugar de prácticas'),
    ('documentos', 'Revisión de documentos', 'revisar', 'Anexos, informes mensuales y ayudantías'),
    ('memos', 'Memos', 'memo', 'Memos de inicio y de culminación'),
    ('seguimiento', 'Seguimiento y visitas', 'ojo', 'Avance de horas, informes y visitas'),
    IMPREVISTOS, MATRIZ,
]
MODULOS = {
    'coordinador': [
        INICIO, ('coordinacion_periodos', 'Períodos', 'calendario', 'Períodos académicos de prácticas'),
        ('listado', 'Estudiantes habilitados', 'lista', 'Listado del SGA que se envía a la tutora'),
        ('estudiantes', 'Expedientes', 'usuarios', 'Estado de cada estudiante en prácticas'),
        ('resoluciones', 'Resoluciones', 'revisar', 'Resoluciones individuales de inicio y de fin'),
        MATRIZ, CONVENIOS, IMPREVISTOS,
        ('formatos', 'Formatos y feriados', 'documento', 'Formatos oficiales y calendario de feriados'),
        ('coordinacion_solicitudes', 'Solicitudes de corrección', 'editar', 'Cambios de datos pedidos por estudiantes'),
        ('coordinacion_notificaciones', 'Notificaciones', 'campana', 'Historial de correos enviados'),
    ],
    'tutor_academico': TUTORIA,
    'coord_area': TUTORIA,
    'tutor_laboral': [
        INICIO, ('estudiantes', 'Mis practicantes', 'usuarios', 'Estudiantes a tu cargo en la empresa'),
        ('documentos', 'Informes por aprobar', 'revisar', 'Documento técnico e informe final'), IMPREVISTOS,
    ],
    'estudiante': [
        INICIO, ('mi_lugar', 'Mi lugar de prácticas', 'maletin', 'Convenios disponibles y tu asignación'),
        ('mi_plan', 'Planificación', 'calendario', 'Días y actividades de tus prácticas'),
        ('mis_documentos', 'Mis documentos', 'documento', 'Anexos, informes mensuales y documentos finales'),
        IMPREVISTOS, ('mi_expediente', 'Mi expediente', 'carpeta', 'Resoluciones, memos y visitas'),
    ],
    'administrador': [
        ('admin_usuarios', 'Gestión de usuarios', 'usuarios', 'Cuentas y roles'),
        ('admin_carreras', 'Gestión de carreras', 'carrera', 'Carreras y requisitos de prácticas'),
        ('admin_bitacora', 'Auditoría del sistema', 'lista', 'Registro de acciones'),
    ],
}


def modulos(rol, ruta=''):
    return [{'url': reverse(n), 'clave': n, 'nombre': t, 'icono': ICONOS[i], 'desc': d, 'activo': reverse(n) == ruta}
            for n, t, i, d in MODULOS.get(rol, [])]
