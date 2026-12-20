# SIGPP – proceso de prácticas laborales

## 1. Antes de usar (una sola vez)
Ejecuta los archivos completos en el editor SQL de Supabase, en este orden:

| Orden | Archivo | Contenido |
|---|---|---|
| 1 | `sql/schema.sql` | 21 tablas, índices y feriados. **Solo en una base nueva** |
| 2 | `sql/programables/04_vistas.sql` | 28 vistas |
| 3 | `sql/programables/01_funciones.sql` | 33 funciones de lectura |
| 4 | `sql/programables/02_disparadores.sql` | 10 disparadores y la regla de datos fijos del usuario |
| 5 | `sql/programables/03_cursores.sql` | 10 funciones con cursores |
| 6 | `sql/programables/05_procedimientos.sql` | 53 procedimientos almacenados |

Las vistas (04) van antes que las funciones (01) porque varias funciones las usan. Con el orden numérico, la
instalación falla.

Los cinco programables son repetibles y no borran tablas ni registros. `schema.sql` se detiene sin cambiar nada si las
tablas ya existen. Los pasos para el `.env` y la primera cuenta de administrador están en `README.md`.

Para la presentación, `sql/demo_cursores_disparadores.sql` muestra los 10 cursores y los 10 disparadores con datos
de ejemplo que se deshacen al final.

## 2. Ejecutar
```
venv\Scripts\activate
python manage.py runserver
```

## 3. Roles
| Rol | Qué hace |
|---|---|
| Administrador | Cuentas, carreras y sus requisitos, Auditoría del sistema |
| Coordinador de Carrera | Períodos, listado de habilitados, resoluciones, formatos y feriados, decide los imprevistos |
| Tutor Académico (tutora de prácticas) | Empresas, convenios, tutores laborales, asignación, revisión de documentos, memos y visitas |
| Coordinador de Área | Lo mismo que la tutora, para suplirla; además puede aprobar los documentos finales |
| Tutor Laboral | Aprueba el documento técnico y el informe final; confirma imprevistos |
| Estudiante | Elige lugar, planifica, sube documentos y reporta imprevistos |

## 4. Recorrido
1. Administrador: crea las cuentas de Tutor Académico y Coordinador de Área, y revisa los requisitos de la carrera.
2. Coordinador: en *Estudiantes habilitados* carga el reporte del SGA y lo envía a la tutora.
   El CSV lleva las columnas `cedula;apellidos;nombres;correo;semestre;condicion`.
3. Tutora: registra *Empresas*, *Convenios* (tipo, vigencia y cupos) y *Tutores laborales*.
4. Estudiante: elige un convenio, propone otra empresa, deja decidir a la tutora o canjea su ayudantía de cátedra.
5. Tutora: asigna el lugar. El sistema reparte las 240 horas sin feriados ni días no laborables.
6. Estudiante: describe sus actividades, descarga los anexos llenos, los firma y los sube. La tutora los revisa.
7. Tutora: emite el memo de inicio. Coordinador: emite la resolución individual de inicio.
8. Estudiante: sube un informe por mes. La tutora los revisa y registra sus visitas.
9. Al completar las horas, el estudiante sube el documento técnico y el informe final; los aprueba el tutor laboral.
10. Tutora: emite el memo de culminación. Coordinador: emite la resolución de fin.

Imprevistos: estudiante → tutor laboral → tutora → coordinación (continúa, se reconocen horas o se retira).
La *Matriz de prácticas* se genera sola y se exporta para Excel.

## 5. Notas
- El estudiante se enlaza a su expediente por la cédula con la que se registra.
- Las resoluciones se descargan en PDF para enviarlas por Quipux, que es un sistema aparte.
- Revisa cada año los feriados en *Formatos y feriados* (el SQL carga las fechas originales, sin traslados).
- Correos: por defecto salen en la consola y quedan en *Notificaciones*. Para SMTP real define
  `EMAIL_BACKEND`, `EMAIL_HOST`, `EMAIL_PORT`, `EMAIL_HOST_USER` y `EMAIL_HOST_PASSWORD` en `.env`.
- Las reglas del proceso están en `core/flujo.py` y los módulos de cada rol en `core/menu.py`.

## 6. Pantallas y programables
Los programables están en `sql/programables/`: las `v_*` en 04, las `fn_*` en 01 y los `sp_*` en 05.
Roles: E estudiante, TL tutor laboral, TA tutor académico, CA coordinador de área, CC coordinador de carrera,
A administrador.

La tabla incluye lo que cada pantalla usa a través de `core/flujo.py`, `core/auth.py` y `core/utils.py`. Todas las
pantallas internas usan además `fn_usuario_sesion` (sesión) y `v_periodo` (selector de período).

### Acceso
| Pantalla | Ruta | Roles | Vista de Django | Lee | Escribe |
|---|---|---|---|---|---|
| Inicio de sesión | `/` | Público | `views.login` | `fn_usuario_acceso` | `sp_crear_sesion` |
| Registro de estudiantes | `/registro/` | Público | `views.registro` | `v_carrera`, `v_carrera_detalle`, `v_usuario` | `sp_crear_sesion`, `sp_registrar_estudiante` |
| Cerrar sesión | `/logout/` | Todos | `views.logout` | — | `sp_cerrar_sesion` |
| Elegir período | `/periodo/elegir/` | Todos | `views.elegir_periodo` | — | — |

### Compartidas
| Pantalla | Ruta | Roles | Vista de Django | Lee | Escribe |
|---|---|---|---|---|---|
| Inicio | `/inicio/` | E, TL, TA, CA, CC | `views_comunes.inicio` | `fn_documentos_estudiante`, `fn_estados_practicas`, `fn_pendientes_inicio`, `fn_practica_estudiante`, `fn_resumen_plan`, `v_carrera`, `v_documento_actual`, `v_plan_actividad`, `v_practica_completa` | `sp_solicitar_correccion`, `sp_vincular_practica_estudiante` |
| Expediente | `/expediente/<int:pk>/` | TL, TA, CA, CC | `views_comunes.expediente` | `fn_bloquear_practica`, `fn_documentos_estudiante`, `fn_practicas_visibles`, `fn_resumen_plan`, `v_documento_actual`, `v_empresa`, `v_imprevisto`, `v_plan_actividad`, `v_practica_completa`, `v_resolucion`, `v_tutor_laboral`, `v_visita` | `sp_asignar_practica`, `sp_cambiar_tutor_practica`, `sp_devolver_practica`, `sp_reactivar_practica`, `sp_rechazar_documento`, `sp_registrar_bitacora`, `sp_registrar_notificacion`, `sp_retirar_practica` |
| Matriz de prácticas | `/matriz/` | TA, CA, CC | `views_comunes.matriz` | `fn_practicas_visibles`, `v_matriz_practica`, `v_practica_completa` | — |
| Exportar la matriz | `/matriz/exportar/` | TA, CA, CC | `views_comunes.matriz_exportar` | `fn_practicas_visibles`, `v_matriz_practica`, `v_practica_completa` | — |
| Imprevistos | `/imprevistos/` | E, TL, TA, CA, CC | `views_comunes.imprevistos` | `fn_bloquear_practica`, `fn_practica_estudiante`, `fn_practicas_visibles`, `v_coordinador_activo`, `v_imprevisto`, `v_practica_completa` | `sp_avanzar_practica`, `sp_registrar_bitacora`, `sp_registrar_notificacion`, `sp_reportar_imprevisto`, `sp_resolver_imprevisto`, `sp_retirar_practica`, `sp_tramitar_imprevisto`, `sp_vincular_practica_estudiante` |
| Descargar documento | `/documento/<int:pk>/` | E, TL, TA, CA, CC | `views_comunes.documento_descargar` | `fn_documento_descarga` | — |
| Descargar anexo lleno | `/expediente/<int:pk>/anexo/<str:tipo>/` | E, TA, CA, CC | `views_comunes.anexo_descargar` | `fn_practicas_visibles`, `fn_resumen_plan`, `v_plan_actividad`, `v_practica_completa` | — |
| Descargar memo | `/memo/<int:pk>/` | TA, CA, CC | `views_comunes.memo_descargar` | `v_memo`, `v_practica_completa` | — |
| Descargar resolución | `/resolucion/<int:pk>/` | E, TL, TA, CA, CC | `views_comunes.resolucion_descargar` | `fn_practicas_visibles`, `v_practica_completa`, `v_requisito_carrera`, `v_resolucion` | — |
| Descargar formato | `/formato/<str:tipo>/` | E, TL, TA, CA, CC | `views_comunes.formato_descargar` | `fn_formato_archivo` | — |

### Tutoría y coordinación de área
| Pantalla | Ruta | Roles | Vista de Django | Lee | Escribe |
|---|---|---|---|---|---|
| Empresas | `/tutoria/empresas/` | TA, CA | `views_tutoria.empresas` | `fn_empresas_periodo`, `v_empresa` | `sp_guardar_convenio`, `sp_guardar_empresa`, `sp_registrar_bitacora` |
| Convenios | `/tutoria/convenios/` | TA, CA, CC | `views_tutoria.convenios` | `fn_convenios_periodo`, `v_convenio`, `v_empresa` | `sp_guardar_convenio`, `sp_registrar_bitacora` |
| Tutores laborales | `/tutoria/tutores-laborales/` | TA, CA | `views_tutoria.tutores` | `fn_practicantes_tutor`, `fn_tutor_a_cargo`, `fn_usuario_registrado`, `v_empresa`, `v_tutor_laboral` | `sp_actualizar_tutor_laboral`, `sp_cambiar_estado_tutor`, `sp_crear_tutor_laboral`, `sp_registrar_bitacora` |
| Asignación de estudiantes, Expedientes o Mis practicantes | `/tutoria/estudiantes/` | TL, TA, CA, CC | `views_tutoria.estudiantes` | `fn_bloquear_practica`, `fn_lugares_asignables`, `fn_practicantes_tutor`, `fn_practicas_visibles`, `fn_tutor_a_cargo`, `fn_usuario_registrado`, `v_empresa`, `v_practica_completa`, `v_tutor_laboral` | `sp_actualizar_tutor_laboral`, `sp_asignar_practica`, `sp_cambiar_estado_tutor`, `sp_cambiar_tutor_practica`, `sp_crear_tutor_laboral`, `sp_reactivar_practica`, `sp_registrar_bitacora`, `sp_registrar_notificacion`, `sp_retirar_practica` |
| Revisión de documentos o Informes por aprobar | `/tutoria/documentos/` | TL, TA, CA | `views_tutoria.documentos` | `fn_bloquear_practica`, `fn_documentos_pendientes`, `fn_practicas_visibles`, `fn_resumen_plan`, `v_documento_revision`, `v_plan_actividad` | `sp_aprobar_documento`, `sp_avanzar_practica`, `sp_rechazar_documento`, `sp_registrar_bitacora`, `sp_registrar_notificacion` |
| Memos | `/tutoria/memos/` | TA, CA | `views_tutoria.memos` | `fn_bloquear_practica`, `fn_practicas_visibles`, `v_coordinador_activo`, `v_memo`, `v_memo_estudiantes`, `v_practica_completa` | `sp_crear_memo`, `sp_registrar_bitacora`, `sp_registrar_notificacion` |
| Seguimiento y visitas | `/tutoria/seguimiento/` | TA, CA | `views_tutoria.seguimiento` | `fn_bloquear_practica`, `fn_seguimiento`, `v_practica_completa` | `sp_registrar_bitacora`, `sp_registrar_visita` |

### Estudiante
| Pantalla | Ruta | Roles | Vista de Django | Lee | Escribe |
|---|---|---|---|---|---|
| Mi lugar de prácticas | `/estudiante/lugar/` | E | `views_estudiante.mi_lugar` | `fn_lugares_disponibles`, `fn_practica_estudiante`, `v_tutor_academico_activo` | `sp_elegir_preferencia`, `sp_rechazar_practica`, `sp_registrar_notificacion`, `sp_retirar_ayudantia`, `sp_solicitar_ayudantia`, `sp_vincular_practica_estudiante` |
| Planificación | `/estudiante/planificacion/` | E | `views_estudiante.mi_plan` | `fn_plan_editable`, `fn_practica_estudiante`, `fn_resumen_plan`, `v_plan_actividad` | `sp_guardar_plan`, `sp_regenerar_plan`, `sp_vincular_practica_estudiante` |
| Mis documentos | `/estudiante/documentos/` | E | `views_estudiante.mis_documentos` | `fn_documentos_estudiante`, `fn_practica_estudiante`, `fn_resumen_plan`, `v_formato` | `sp_subir_documento`, `sp_vincular_practica_estudiante` |
| Mi expediente | `/estudiante/expediente/` | E | `views_comunes.mi_expediente` | `fn_documentos_estudiante`, `fn_practica_estudiante`, `fn_resumen_plan`, `v_documento_actual`, `v_imprevisto`, `v_plan_actividad`, `v_practica_completa`, `v_resolucion`, `v_visita` | `sp_vincular_practica_estudiante` |

### Coordinación de carrera
| Pantalla | Ruta | Roles | Vista de Django | Lee | Escribe |
|---|---|---|---|---|---|
| Períodos | `/coordinacion/periodos/` | CC | `views.coordinacion_periodos` | `fn_practicas_por_periodo` | `sp_actualizar_periodo`, `sp_cambiar_estado_periodo`, `sp_crear_periodo`, `sp_registrar_bitacora` |
| Estudiantes habilitados | `/coordinacion/habilitados/` | CC | `views_coordinacion.listado` | `fn_bloquear_practica`, `fn_destinatarios_listado`, `fn_practicas_visibles`, `fn_verificar_cedulas`, `v_carrera`, `v_practica_completa`, `v_requisito_carrera` | `sp_enviar_listado`, `sp_habilitar_practicas`, `sp_quitar_practica`, `sp_registrar_bitacora`, `sp_registrar_notificacion` |
| Resoluciones | `/coordinacion/resoluciones/` | CC | `views_coordinacion.resoluciones` | `fn_bloquear_practica`, `fn_practicas_visibles`, `v_practica_completa`, `v_resolucion` | `sp_emitir_resolucion`, `sp_registrar_bitacora`, `sp_registrar_notificacion` |
| Formatos y feriados | `/coordinacion/formatos/` | CC | `views_coordinacion.formatos` | `v_feriado`, `v_formato_cargado` | `sp_guardar_feriado`, `sp_guardar_formato`, `sp_quitar_feriado`, `sp_quitar_formato`, `sp_registrar_bitacora` |
| Solicitudes de corrección | `/coordinacion/solicitudes/` | CC | `views_coordinacion.coordinacion_solicitudes` | `fn_solicitudes_periodo`, `v_solicitud_correccion` | `sp_registrar_bitacora`, `sp_registrar_notificacion`, `sp_resolver_solicitud` |
| Notificaciones | `/coordinacion/notificaciones/` | CC | `views_coordinacion.coordinacion_notificaciones` | `fn_notificaciones_periodo`, `v_notificacion` | `sp_reenviar_notificacion` |

### Administración
| Pantalla | Ruta | Roles | Vista de Django | Lee | Escribe |
|---|---|---|---|---|---|
| Gestión de usuarios | `/panel-admin/usuarios/` | A | `views.admin_usuarios` | `fn_buscar_usuarios`, `v_carrera`, `v_carrera_detalle`, `v_usuario` | `sp_actualizar_usuario`, `sp_cambiar_estado_usuario`, `sp_crear_usuario`, `sp_registrar_bitacora` |
| Gestión de carreras | `/panel-admin/carreras/` | A | `views.admin_carreras` | `v_carrera`, `v_carrera_detalle`, `v_facultad` | `sp_actualizar_carrera`, `sp_crear_carrera`, `sp_crear_facultad`, `sp_registrar_bitacora` |
| Auditoría del sistema | `/panel-admin/bitacora/` | A | `views.admin_bitacora` | `fn_buscar_bitacora` | — |
| Exportar la auditoría | `/panel-admin/bitacora/exportar/` | A | `views.admin_bitacora_exportar` | `fn_buscar_bitacora` | — |

### Programables que no llama ninguna pantalla directamente
| Programable | Quién lo usa |
|---|---|
| `fn_bloquear_practica_estudiante` | `sp_elegir_preferencia`, `sp_guardar_plan`, `sp_rechazar_practica`, `sp_regenerar_plan`, `sp_retirar_ayudantia`, `sp_solicitar_ayudantia`, `sp_subir_documento` |
| `fn_cupos_usados` | `cur_empresas_de_ciudad`, `sp_asignar_practica`, `sp_reactivar_practica`, `tf_practica_hay_cupo` |
| `fn_practicas_en_curso` | `fn_pendientes_inicio`, `fn_seguimiento` |
| `fn_rango_periodo` | `fn_notificaciones_periodo`, `fn_pendientes_inicio`, `fn_solicitudes_periodo` |
| `fn_validar_cedula` | `cur_revisar_solicitudes`, `fn_verificar_cedulas`, `sp_solicitar_correccion`, `tf_usuario_validar_cedula` |
| `sp_activar_periodo` | `sp_cambiar_estado_periodo`, `sp_crear_periodo` |
| `sp_generar_plan` | `sp_asignar_practica`, `sp_resolver_imprevisto` |
| `v_bitacora` | `fn_buscar_bitacora` |
| `v_practica_detalle` | `fn_bloquear_practica_estudiante`, `fn_practica_estudiante`, `sp_elegir_preferencia`, `sp_guardar_plan`, `sp_rechazar_practica`, `sp_regenerar_plan`, `sp_retirar_ayudantia`, `sp_solicitar_ayudantia`, `sp_subir_documento` |

Los cursores (`cur_*`, archivo 03) son consultas de apoyo para el editor SQL: ninguna pantalla los usa.

### Disparadores
Actúan solos cuando un procedimiento escribe en la tabla (archivo 02).

| Disparador | Tabla | Qué hace |
|---|---|---|
| `trg_usuario_validar_cedula` | usuario | Rechaza el registro de un estudiante con cédula no válida |
| `trg_usuario_normalizar` | usuario | Ordena espacios y mayúsculas de los nombres y el correo |
| `trg_practica_validar` | practica | Exige período abierto, semestre mínimo y cuenta de estudiante |
| `trg_practica_hay_cupo` | practica | Impide superar los cupos del convenio |
| `trg_practica_reubicar` | practica | Devuelve los documentos al cambiar los datos de la asignación |
| `trg_practica_bitacora` | practica | Anota en la auditoría cada cambio de estado |
| `trg_resolucion_requiere_memo` | resolucion | Exige el memo antes de la resolución |
| `trg_documento_calcular` | documento | Calcula el tamaño del archivo y limpia las horas que no corresponden |
| `trg_visita_validar` | visita | Solo admite visitas de prácticas en curso y hasta hoy |
| `trg_solicitud_resolver` | solicitud_correccion | Aplica la corrección aprobada y evita resolverla dos veces |
| `usuario_datos_fijos_trg` | usuario | Impide cambiar los datos de registro sin una corrección aprobada |
