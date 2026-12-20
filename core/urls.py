from django.urls import path

from . import views, views_comunes, views_coordinacion, views_estudiante, views_tutoria

urlpatterns = [
    path('', views.landing, name='landing'),
    path('login/', views.login, name='login'),
    path('registro/', views.registro, name='registro'),
    path('logout/', views.logout, name='logout'),
    path('periodo/elegir/', views.elegir_periodo, name='elegir_periodo'),

    # Páginas compartidas por los roles del proceso
    path('inicio/', views_comunes.inicio, name='inicio'),
    path('expediente/<int:pk>/', views_comunes.expediente, name='expediente'),
    path('matriz/', views_comunes.matriz, name='matriz'),
    path('matriz/exportar/', views_comunes.matriz_exportar, name='matriz_exportar'),
    path('imprevistos/', views_comunes.imprevistos, name='imprevistos'),
    path('documento/<int:pk>/', views_comunes.documento_descargar, name='documento_descargar'),
    path('expediente/<int:pk>/anexo/<str:tipo>/', views_comunes.anexo_descargar, name='anexo_descargar'),
    path('memo/<int:pk>/', views_comunes.memo_descargar, name='memo_descargar'),
    path('resolucion/<int:pk>/', views_comunes.resolucion_descargar, name='resolucion_descargar'),
    path('formato/<str:tipo>/', views_comunes.formato_descargar, name='formato_descargar'),

    # Tutora de prácticas y coordinador de área (algunas también las consulta la coordinación o el tutor laboral)
    path('tutoria/empresas/', views_tutoria.empresas, name='empresas'),
    path('tutoria/convenios/', views_tutoria.convenios, name='convenios'),
    path('tutoria/tutores-laborales/', views_tutoria.tutores, name='tutores'),
    path('tutoria/estudiantes/', views_tutoria.estudiantes, name='estudiantes'),
    path('tutoria/documentos/', views_tutoria.documentos, name='documentos'),
    path('tutoria/memos/', views_tutoria.memos, name='memos'),
    path('tutoria/seguimiento/', views_tutoria.seguimiento, name='seguimiento'),

    # Estudiante
    path('estudiante/lugar/', views_estudiante.mi_lugar, name='mi_lugar'),
    path('estudiante/planificacion/', views_estudiante.mi_plan, name='mi_plan'),
    path('estudiante/documentos/', views_estudiante.mis_documentos, name='mis_documentos'),
    path('estudiante/expediente/', views_comunes.mi_expediente, name='mi_expediente'),

    # Coordinación de carrera
    path('coordinacion/periodos/', views.coordinacion_periodos, name='coordinacion_periodos'),
    path('coordinacion/habilitados/', views_coordinacion.listado, name='listado'),
    path('coordinacion/resoluciones/', views_coordinacion.resoluciones, name='resoluciones'),
    path('coordinacion/formatos/', views_coordinacion.formatos, name='formatos'),
    path('coordinacion/solicitudes/', views_coordinacion.coordinacion_solicitudes, name='coordinacion_solicitudes'),
    path('coordinacion/notificaciones/', views_coordinacion.coordinacion_notificaciones, name='coordinacion_notificaciones'),

    # Admin (interno del sistema, no confundir con /admin/ de Django)
    path('panel-admin/bitacora/', views.admin_bitacora, name='admin_bitacora'),
    path('panel-admin/bitacora/exportar/', views.admin_bitacora_exportar, name='admin_bitacora_exportar'),
    path('panel-admin/carreras/', views.admin_carreras, name='admin_carreras'),
    path('panel-admin/usuarios/', views.admin_usuarios, name='admin_usuarios'),
]
