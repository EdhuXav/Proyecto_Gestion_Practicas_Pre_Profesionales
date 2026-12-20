# Programables antiguos pendientes de limpieza

Revisión del 20/12/2026 en la base de desarrollo, buscando su uso en `core/*.py` y en el resto de programables.
**No se ha borrado nada.** Volver a comprobar el uso antes de eliminar, al terminar la migración de todos los módulos.

## 1. En uso: conservar

| Objeto | Dónde se usa |
|---|---|
| `fn_validar_cedula` | `fn_verificar_cedulas`, `sp_solicitar_correccion`, `tf_usuario_validar_cedula`, `cur_revisar_solicitudes` |
| `sp_registrar_estudiante` | `core/views.py` |
| `sp_activar_periodo` | `sp_crear_periodo`, `sp_cambiar_estado_periodo` |
| `tf_usuario_validar_cedula` (`trg_usuario_validar_cedula`) | Disparador activo en `usuario` |
| `tf_usuario_normalizar` (`trg_usuario_normalizar`) | Disparador activo en `usuario` |
| `usuario_datos_fijos` (`usuario_datos_fijos_trg`) | Disparador activo en `usuario` |
| `tf_solicitud_resolver` (`trg_solicitud_resolver`) | Disparador activo en `solicitud_correccion` |

## 2. En uso, pero depende del modelo antiguo: adaptar

| Objeto | Qué revisar |
|---|---|
| `periodo_fechas_validas` (`periodo_fechas_validas_trg`) | Disparador activo en `periodo` que consulta `convocatoria` |

## 3. Compatibles con el modelo vigente, sin uso desde Python: reutilizar o eliminar

- Funciones: `fn_convenio_vigente`, `fn_periodo_activo`
- Vistas: `v_carrera_facultad`, `v_empresas_convenio`, `v_bitacora_detalle`
- Procedimiento: `sp_registrar_empresa_con_convenio`
- Cursores: `cur_convenios_por_vencer`, `cur_depurar_sesiones`, `cur_revisar_solicitudes`

`v_carrera_facultad` y `v_bitacora_detalle` quedaron reemplazadas por `v_carrera_detalle` y `v_bitacora` (16_administracion.sql).
`v_empresas_convenio` usa `fn_convenio_vigente`: si se elimina una, revisar la otra.

## 4. Modelo antiguo (convocatoria, vacante, inscripción, asignación...) sin uso desde Python: candidatos a eliminar

**Funciones** (`01_funciones.sql`): `fn_estado_convocatoria`, `fn_vacantes_ocupadas`, `fn_vacantes_disponibles`,
`fn_cumple_minimo`, `fn_posicion_inscripcion`, `fn_empresas_con_vacantes`, `fn_promedio_evaluacion`

**Disparadores** (`02_disparadores.sql`), con su función `tf_*`: `trg_inscripcion_validar`, `trg_asignacion_hay_vacante`,
`trg_asignacion_requiere_cumple`, `trg_verificacion_calcular`, `trg_asignacion_reubicar`, `trg_evaluacion_validar`,
`trg_asignacion_bitacora`

**Disparadores de `schema.sql`**: `convocatoria_valida_trg` (`convocatoria_valida`),
`inscripcion_fecha_fija_trg` (`inscripcion_fecha_fija`)

**Cursores** (`03_cursores.sql`): `cur_sugerir_asignaciones`, `cur_inscritos_sin_verificar`, `cur_proponer_reubicacion`,
`cur_resumen_periodo`, `cur_recordatorio_inscripcion`, `cur_ranking_empresas_evaluacion`, `cur_empresas_de_ciudad`

**Vistas** (`04_vistas.sql` y `schema.sql`): `v_vacantes_disponibles`, `v_inscripciones_ordenadas`, `v_estado_estudiante`,
`v_asignaciones_vigentes`, `v_pendientes_reubicar`, `v_evaluaciones_detalle`, `v_resumen_convocatoria`, `v_convocatoria`

**Procedimientos** (`05_procedimientos.sql`): `sp_crear_convocatoria`, `sp_registrar_vacante`, `sp_inscribir_estudiante`,
`sp_verificar_inscripcion`, `sp_asignar_estudiante`, `sp_reubicar_estudiante`, `sp_registrar_evaluacion`

Orden sugerido al eliminar: disparadores, procedimientos y cursores, vistas y, al final, funciones.
