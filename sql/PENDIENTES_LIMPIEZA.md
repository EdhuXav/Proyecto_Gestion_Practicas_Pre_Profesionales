# Limpieza de programables antiguos

**Hecha el 20/12/2026** en la base de desarrollo con `17_limpieza.sql`, que después se retiró del
proyecto: una base nueva no lo necesita.

Si otra base todavía tiene los programables del modelo anterior, recupera los archivos del commit `62d62e2` y ejecuta allí,
en este orden: `sql/07_modulos_faltantes.sql`, `sql/08_flujo_practicas_laborales.sql`, los de `sql/programables/` por su
número (01 a 17) y, al final, los cinco actuales. No ejecutes el `schema.sql` de ese commit: borra las tablas. Para ver el archivo de limpieza:
`git show 62d62e2:sql/programables/17_limpieza.sql`.

## 1. Conservados, sin permiso público

| Objeto | Archivo | Dónde se usa |
|---|---|---|
| `fn_validar_cedula` | 01 | `fn_verificar_cedulas`, `sp_solicitar_correccion`, `tf_usuario_validar_cedula`, `cur_revisar_solicitudes` |
| `sp_registrar_estudiante` | 05 | `core/views.py` |
| `sp_activar_periodo` | 05 | `sp_crear_periodo`, `sp_cambiar_estado_periodo` |
| `tf_usuario_validar_cedula`, `tf_usuario_normalizar` | 02 | Disparadores de `usuario` |
| `usuario_datos_fijos` | 02 | Disparador de `usuario` |
| `tf_solicitud_resolver` | 02 | Disparador de `solicitud_correccion` |

## 2. Disparadores adaptados (`02_disparadores.sql`)

| Antes | Ahora |
|---|---|
| `trg_inscripcion_validar` | `trg_practica_validar` |
| `trg_asignacion_hay_vacante` | `trg_practica_hay_cupo` |
| `trg_asignacion_requiere_cumple` | `trg_resolucion_requiere_memo` |
| `trg_verificacion_calcular` | `trg_documento_calcular` |
| `trg_asignacion_reubicar` | `trg_practica_reubicar` |
| `trg_evaluacion_validar` | `trg_visita_validar` |
| `trg_asignacion_bitacora` | `trg_practica_bitacora` |

## 3. Cursores adaptados (`03_cursores.sql`)

| Antes | Ahora |
|---|---|
| `cur_sugerir_asignaciones` | igual, con período y empresa |
| `cur_inscritos_sin_verificar` | `cur_documentos_sin_revisar` |
| `cur_proponer_reubicacion` | `cur_proponer_lugares` |
| `cur_resumen_periodo` | igual, por carrera |
| `cur_recordatorio_inscripcion` | `cur_recordatorio_estudiantes` |
| `cur_ranking_empresas_evaluacion` | `cur_ranking_empresas_visitas` |
| `cur_empresas_de_ciudad` | igual, con ciudad y período |
| `cur_convenios_por_vencer` | igual, con la fecha de Guayaquil |
| `cur_revisar_solicitudes`, `cur_depurar_sesiones` | sin cambios |

## 4. Eliminados sin reemplazo directo

- Disparadores con su función: `convocatoria_valida_trg`, `inscripcion_fecha_fija_trg`, `periodo_fechas_validas_trg`.
- Los demás procedimientos, vistas y funciones del modelo anterior: la lista completa está en `17_limpieza.sql`
  del commit `62d62e2`.

## 5. Pendiente: decidir

- Tablas del modelo anterior, sin uso: `convocatoria`, `convocatoria_carrera`, `vacante`, `inscripcion`, `record_academico`,
  `verificacion`, `asignacion`, `evaluacion`, `delegacion`, `delegacion_convocatoria`, `propuesta` y `desistimiento`.
  Solo `convocatoria` y `convocatoria_carrera` tienen datos (una fila cada una). No se han tocado.
- La columna `carrera.min_asignaturas` ya no se usa, pero la tabla la exige y `sp_crear_carrera` la escribe.
- Las columnas `empresa.activo` y `convenio.activo` existen solo en la base de desarrollo. Ningún archivo ni pantalla
  las usa, y `schema.sql` no las crea.
