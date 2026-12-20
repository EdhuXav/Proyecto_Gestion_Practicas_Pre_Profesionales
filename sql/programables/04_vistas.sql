-- =====================================================================
-- 04_vistas.sql
-- 28 vistas, agrupadas por módulo.
-- Orden de instalación: schema.sql, 04, 01, 02, 03 y 05.
-- Las vistas van primero porque varias funciones las usan como tipo de resultado.
-- Es repetible: no borra tablas ni registros.
--
-- security_invoker: respetan el RLS de las tablas. Las columnas relacion__campo
-- permiten cargar la fila en los modelos (core/bd.py).
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- Portal del estudiante (core/views_estudiante.py)
-- ---------------------------------------------------------------------

-- V01 | Expediente con los nombres de empresa, preferencia y tutores
CREATE OR REPLACE VIEW v_practica_detalle WITH (security_invoker = true) AS
SELECT p.id, p.periodo_id, p.carrera_id, p.cedula, p.apellidos, p.nombres,
       btrim(p.apellidos || ' ' || p.nombres) AS nombre_completo,
       p.estudiante_id, p.enviado_en, p.modalidad, p.estado,
       CASE p.estado
           WHEN 'habilitado'  THEN 'Debe elegir lugar'
           WHEN 'preferencia' THEN 'Espera asignación de lugar'
           WHEN 'asignado'    THEN 'Entrega de documentos'
           WHEN 'docs_inicio' THEN 'Espera memo de inicio'
           WHEN 'memo_inicio' THEN 'Espera resolución de inicio'
           WHEN 'en_practica' THEN 'En prácticas'
           WHEN 'cierre'      THEN 'Espera memo de fin'
           WHEN 'memo_fin'    THEN 'Espera resolución de fin'
           WHEN 'finalizado'  THEN 'Finalizado'
           WHEN 'ayudantia'   THEN 'Ayudantía en revisión'
           WHEN 'retirado'    THEN 'Retirado'
       END AS estado_nombre,
       p.preferencia, p.pref_empresa_id, pe.nombre AS pref_empresa_nombre, p.pref_detalle,
       p.empresa_id, e.nombre AS empresa_nombre, e.actividad AS empresa_actividad,
       e.direccion AS empresa_direccion, e.sector AS empresa_sector, e.ciudad AS empresa_ciudad,
       p.convenio_id,
       p.tutor_laboral_id, btrim(tl.nombres || ' ' || tl.apellidos) AS tutor_laboral_nombre,
       tl.correo AS tutor_laboral_correo,
       p.asignado_por, btrim(ap.nombres || ' ' || ap.apellidos) AS asignado_por_nombre,
       ap.correo AS asignado_por_correo,
       p.dias_laborales, p.horas_diarias, p.hora_entrada, p.fecha_inicio, p.fecha_fin,
       p.horas_totales, p.horas_reconocidas, p.reanudacion, p.motivo_retiro
FROM practica p
LEFT JOIN empresa pe ON pe.id = p.pref_empresa_id
LEFT JOIN empresa e  ON e.id  = p.empresa_id
LEFT JOIN usuario tl ON tl.id = p.tutor_laboral_id
LEFT JOIN usuario ap ON ap.id = p.asignado_por;

-- V02 | Días de la planificación con el nombre del feriado, si cae en uno
CREATE OR REPLACE VIEW v_plan_actividad WITH (security_invoker = true) AS
SELECT a.id, a.practica_id, a.fecha, a.horas, a.actividad, f.nombre AS feriado
FROM actividad_plan a
LEFT JOIN feriado f ON f.fecha = a.fecha;

-- V03 | Última versión de cada documento, sin el contenido del PDF
CREATE OR REPLACE VIEW v_documento_actual WITH (security_invoker = true) AS
SELECT DISTINCT ON (d.practica_id, d.tipo, d.numero)
       d.id, d.practica_id, d.tipo, d.numero, d.horas, d.nombre_archivo, d.tamano_bytes,
       d.estado, d.observacion, d.subido_en, d.revisado_por, d.revisado_en
FROM documento d
ORDER BY d.practica_id, d.tipo, d.numero, d.id DESC;

-- V04 | Formatos oficiales disponibles, sin el archivo
CREATE OR REPLACE VIEW v_formato WITH (security_invoker = true) AS
SELECT tipo, nombre_archivo, actualizado_por, actualizado_en
FROM formato;

-- V05 | Tutoras de prácticas que reciben los avisos
CREATE OR REPLACE VIEW v_tutor_academico_activo WITH (security_invoker = true) AS
SELECT id, nombres, apellidos, correo
FROM usuario
WHERE rol = 'tutor_academico' AND activo;

-- ---------------------------------------------------------------------
-- Sesión, período, auditoría y correos, usados por todos los roles (core/auth.py y core/utils.py)
-- ---------------------------------------------------------------------

-- V06 | Períodos académicos
CREATE OR REPLACE VIEW v_periodo WITH (security_invoker = true) AS
SELECT id, nombre, fecha_inicio, fecha_fin, estado, creado_en
FROM periodo;

-- ---------------------------------------------------------------------
-- Reglas del proceso de prácticas (core/flujo.py)
-- ---------------------------------------------------------------------

-- V07 | Expediente con todos los datos relacionados. Las columnas
--       relacion__campo permiten cargar la fila en los modelos (core/bd.py).
CREATE OR REPLACE VIEW v_practica_completa WITH (security_invoker = true) AS
SELECT p.id, p.periodo_id, p.carrera_id, p.cedula, p.apellidos, p.nombres, p.correo, p.semestre, p.condicion,
       p.estudiante_id, p.enviado_en, p.modalidad, p.estado, p.preferencia, p.pref_empresa_id, p.pref_detalle,
       p.empresa_id, p.convenio_id, p.tutor_laboral_id, p.asignado_por, p.asignado_en, p.dias_laborales,
       p.horas_diarias, p.hora_entrada, p.fecha_inicio, p.fecha_fin, p.horas_totales, p.horas_reconocidas,
       p.reanudacion, p.memo_inicio_id, p.memo_fin_id, p.motivo_retiro, p.creado_por, p.creado_en,
       pe.nombre AS periodo__nombre, pe.fecha_inicio AS periodo__fecha_inicio,
       pe.fecha_fin AS periodo__fecha_fin, pe.estado AS periodo__estado,
       ca.nombre AS carrera__nombre,
       em.nombre AS empresa__nombre, em.ruc AS empresa__ruc, em.ciudad AS empresa__ciudad,
       em.sector AS empresa__sector, em.direccion AS empresa__direccion, em.actividad AS empresa__actividad,
       em.es_interna AS empresa__es_interna,
       pr.nombre AS pref_empresa__nombre,
       co.empresa_id AS convenio__empresa_id, co.fecha_inicio AS convenio__fecha_inicio,
       co.fecha_fin AS convenio__fecha_fin, co.tipo AS convenio__tipo, co.cupos AS convenio__cupos,
       es.cedula AS estudiante__cedula, es.nombres AS estudiante__nombres, es.apellidos AS estudiante__apellidos,
       es.correo AS estudiante__correo, es.rol AS estudiante__rol, es.ciudad AS estudiante__ciudad,
       es.sector AS estudiante__sector, es.activo AS estudiante__activo,
       tl.cedula AS tutor_laboral__cedula, tl.nombres AS tutor_laboral__nombres,
       tl.apellidos AS tutor_laboral__apellidos, tl.correo AS tutor_laboral__correo,
       tl.rol AS tutor_laboral__rol, tl.activo AS tutor_laboral__activo,
       ap.cedula AS asignado_por__cedula, ap.nombres AS asignado_por__nombres,
       ap.apellidos AS asignado_por__apellidos, ap.correo AS asignado_por__correo,
       ap.rol AS asignado_por__rol, ap.activo AS asignado_por__activo,
       mi.periodo_id AS memo_inicio__periodo_id, mi.tipo AS memo_inicio__tipo,
       mi.numero AS memo_inicio__numero, mi.fecha AS memo_inicio__fecha,
       mf.periodo_id AS memo_fin__periodo_id, mf.tipo AS memo_fin__tipo,
       mf.numero AS memo_fin__numero, mf.fecha AS memo_fin__fecha
FROM practica p
JOIN periodo pe       ON pe.id = p.periodo_id
JOIN carrera ca       ON ca.id = p.carrera_id
LEFT JOIN empresa em  ON em.id = p.empresa_id
LEFT JOIN empresa pr  ON pr.id = p.pref_empresa_id
LEFT JOIN convenio co ON co.id = p.convenio_id
LEFT JOIN usuario es  ON es.id = p.estudiante_id
LEFT JOIN usuario tl  ON tl.id = p.tutor_laboral_id
LEFT JOIN usuario ap  ON ap.id = p.asignado_por
LEFT JOIN memo mi     ON mi.id = p.memo_inicio_id
LEFT JOIN memo mf     ON mf.id = p.memo_fin_id;

-- V08 | Requisitos de prácticas de cada carrera
CREATE OR REPLACE VIEW v_requisito_carrera WITH (security_invoker = true) AS
SELECT carrera_id, siglas, semestre_minimo, asignatura, horas_totales
FROM requisito_carrera;

-- ---------------------------------------------------------------------
-- Páginas compartidas: inicio, expediente, matriz, imprevistos y descargas (core/views_comunes.py)
-- ---------------------------------------------------------------------

-- V09 | Carreras
CREATE OR REPLACE VIEW v_carrera WITH (security_invoker = true) AS
SELECT id, nombre
FROM carrera;

-- V10 | Coordinadores que reciben los avisos
CREATE OR REPLACE VIEW v_coordinador_activo WITH (security_invoker = true) AS
SELECT id, nombres, apellidos, correo
FROM usuario
WHERE rol = 'coordinador' AND activo;

-- V11 | Imprevistos con el estudiante, su lugar y el estado de su expediente
CREATE OR REPLACE VIEW v_imprevisto WITH (security_invoker = true) AS
SELECT i.id, i.practica_id, i.fecha, i.descripcion, i.estado, i.horas_cumplidas, i.nota_laboral,
       i.nota_academica, i.resultado, i.nota_coordinacion, i.creado_en, i.resuelto_en,
       p.apellidos AS practica__apellidos, p.nombres AS practica__nombres, p.estado AS practica__estado,
       p.modalidad AS practica__modalidad, p.empresa_id AS practica__empresa_id,
       e.nombre AS practica__empresa__nombre
FROM imprevisto i
JOIN practica p     ON p.id = i.practica_id
LEFT JOIN empresa e ON e.id = p.empresa_id;

-- V12 | Resoluciones con quien las emitió
CREATE OR REPLACE VIEW v_resolucion WITH (security_invoker = true) AS
SELECT r.id, r.practica_id, r.tipo, r.numero, r.fecha, r.emitida_por,
       u.nombres AS emitida_por__nombres, u.apellidos AS emitida_por__apellidos
FROM resolucion r
JOIN usuario u ON u.id = r.emitida_por;

-- V13 | Visitas de seguimiento con quien las registró
CREATE OR REPLACE VIEW v_visita WITH (security_invoker = true) AS
SELECT v.id, v.practica_id, v.fecha, v.cumple, v.observaciones, v.registrada_por,
       u.nombres AS registrada_por__nombres, u.apellidos AS registrada_por__apellidos
FROM visita v
JOIN usuario u ON u.id = v.registrada_por;

-- V14 | Memos con quien los emitió
CREATE OR REPLACE VIEW v_memo WITH (security_invoker = true) AS
SELECT m.id, m.periodo_id, m.tipo, m.numero, m.fecha, m.emitido_por,
       u.nombres AS emitido_por__nombres, u.apellidos AS emitido_por__apellidos, u.rol AS emitido_por__rol
FROM memo m
JOIN usuario u ON u.id = m.emitido_por;

-- V15 | Expedientes que entran en la matriz (desde que tienen lugar), con las siglas y las resoluciones
CREATE OR REPLACE VIEW v_matriz_practica WITH (security_invoker = true) AS
SELECT p.id AS practica_id, coalesce(q.siglas, '') AS siglas,
       ri.id AS res_inicio_id, ri.numero AS res_inicio_numero,
       rf.id AS res_fin_id, rf.numero AS res_fin_numero
FROM practica p
LEFT JOIN requisito_carrera q ON q.carrera_id = p.carrera_id
LEFT JOIN resolucion ri       ON ri.practica_id = p.id AND ri.tipo = 'inicio'
LEFT JOIN resolucion rf       ON rf.practica_id = p.id AND rf.tipo = 'fin'
WHERE p.estado IN ('asignado', 'docs_inicio', 'memo_inicio', 'en_practica', 'cierre', 'memo_fin', 'finalizado');

-- ---------------------------------------------------------------------
-- Tutoría y coordinación de área (core/views_tutoria.py)
-- ---------------------------------------------------------------------

-- V16 | Empresas y departamentos internos
CREATE OR REPLACE VIEW v_empresa WITH (security_invoker = true) AS
SELECT id, nombre, ruc, ciudad, sector, telefono, correo_contacto, responsable_laboral,
       direccion, actividad, es_interna
FROM empresa;

-- V17 | Convenios con su empresa
CREATE OR REPLACE VIEW v_convenio WITH (security_invoker = true) AS
SELECT c.id, c.empresa_id, c.fecha_inicio, c.fecha_fin, c.tipo, c.cupos,
       e.nombre AS empresa__nombre, e.ciudad AS empresa__ciudad
FROM convenio c
JOIN empresa e ON e.id = c.empresa_id;

-- V18 | Tutores laborales con su empresa, sin la contraseña cifrada
CREATE OR REPLACE VIEW v_tutor_laboral WITH (security_invoker = true) AS
SELECT u.id, u.cedula, u.nombres, u.apellidos, u.correo, u.rol, u.activo,
       t.empresa_id, e.nombre AS empresa_nombre
FROM usuario u
LEFT JOIN tutor_empresa t ON t.usuario_id = u.id
LEFT JOIN empresa e       ON e.id = t.empresa_id
WHERE u.rol = 'tutor_laboral';

-- V19 | Todas las versiones de los documentos con el estudiante y quien las revisó, sin el PDF
CREATE OR REPLACE VIEW v_documento_revision WITH (security_invoker = true) AS
SELECT d.id, d.practica_id, d.tipo, d.numero, d.horas, d.nombre_archivo, d.tamano_bytes, d.estado,
       d.observacion, d.subido_en, d.revisado_por, d.revisado_en,
       p.apellidos AS practica__apellidos, p.nombres AS practica__nombres, p.estado AS practica__estado,
       p.modalidad AS practica__modalidad, p.empresa_id AS practica__empresa_id,
       e.nombre AS practica__empresa__nombre,
       r.nombres AS revisado_por__nombres, r.apellidos AS revisado_por__apellidos
FROM documento d
JOIN practica p     ON p.id = d.practica_id
LEFT JOIN empresa e ON e.id = p.empresa_id
LEFT JOIN usuario r ON r.id = d.revisado_por;

-- V20 | Estudiantes incluidos en cada memo
CREATE OR REPLACE VIEW v_memo_estudiantes WITH (security_invoker = true) AS
SELECT m.id AS memo_id,
       (SELECT count(*) FROM practica p WHERE p.memo_inicio_id = m.id)::INTEGER AS n_inicio,
       (SELECT count(*) FROM practica p WHERE p.memo_fin_id = m.id)::INTEGER    AS n_fin
FROM memo m;

-- ---------------------------------------------------------------------
-- Coordinación de carrera (core/views_coordinacion.py)
-- ---------------------------------------------------------------------

-- V21 | Solicitudes de corrección con el estudiante y quien las resolvió.
--       valor_nuevo_texto muestra el nombre de la carrera en lugar de su número.
CREATE OR REPLACE VIEW v_solicitud_correccion WITH (security_invoker = true) AS
SELECT s.id, s.estudiante_id, s.campo, s.valor_anterior, s.valor_nuevo, s.estado, s.justificacion,
       s.motivo_rechazo, s.creada_en, s.resuelta_en, s.resuelta_por,
       CASE WHEN s.campo = 'carrera' THEN coalesce(n.nombre, s.valor_nuevo) ELSE s.valor_nuevo END AS valor_nuevo_texto,
       e.cedula AS estudiante__cedula, e.nombres AS estudiante__nombres, e.apellidos AS estudiante__apellidos,
       e.correo AS estudiante__correo, e.carrera_id AS estudiante__carrera_id,
       c.nombre AS estudiante__carrera__nombre,
       r.nombres AS resuelta_por__nombres, r.apellidos AS resuelta_por__apellidos
FROM solicitud_correccion s
JOIN usuario e      ON e.id = s.estudiante_id
LEFT JOIN carrera c ON c.id = e.carrera_id
LEFT JOIN usuario r ON r.id = s.resuelta_por
LEFT JOIN carrera n ON s.campo = 'carrera' AND n.id::TEXT = s.valor_nuevo;

-- V22 | Notificaciones con su destinatario
CREATE OR REPLACE VIEW v_notificacion WITH (security_invoker = true) AS
SELECT n.id, n.usuario_id, n.correo, n.evento, n.asunto, n.cuerpo, n.estado, n.error, n.reintentos,
       n.periodo_id, n.creada_en, u.nombres AS usuario__nombres, u.apellidos AS usuario__apellidos
FROM notificacion n
JOIN usuario u ON u.id = n.usuario_id;

-- V23 | Formatos oficiales con quien los subió, sin el archivo
CREATE OR REPLACE VIEW v_formato_cargado WITH (security_invoker = true) AS
SELECT f.tipo, f.nombre_archivo, f.actualizado_en, f.actualizado_por,
       u.nombres AS actualizado_por__nombres, u.apellidos AS actualizado_por__apellidos
FROM formato f
JOIN usuario u ON u.id = f.actualizado_por;

-- V24 | Feriados
CREATE OR REPLACE VIEW v_feriado WITH (security_invoker = true) AS
SELECT fecha, nombre
FROM feriado;

-- ---------------------------------------------------------------------
-- Acceso, períodos, carreras, usuarios y auditoría (core/views.py)
-- ---------------------------------------------------------------------

-- V25 | Facultades
CREATE OR REPLACE VIEW v_facultad WITH (security_invoker = true) AS
SELECT id, nombre
FROM facultad;

-- V26 | Carreras con su facultad y los requisitos para hacer prácticas.
--       Sin requisitos registrados, semestre_minimo es NULL.
CREATE OR REPLACE VIEW v_carrera_detalle WITH (security_invoker = true) AS
SELECT c.id, c.nombre, c.facultad_id, f.nombre AS facultad__nombre,
       r.siglas, r.semestre_minimo, r.asignatura, r.horas_totales
FROM carrera c
JOIN facultad f               ON f.id = c.facultad_id
LEFT JOIN requisito_carrera r ON r.carrera_id = c.id;

-- V27 | Usuarios con su carrera. No incluye la contraseña cifrada.
CREATE OR REPLACE VIEW v_usuario WITH (security_invoker = true) AS
SELECT u.id, u.cedula::TEXT AS cedula, u.nombres, u.apellidos, u.correo, u.rol, u.carrera_id,
       u.ciudad, u.sector, u.activo, u.creado_en, c.nombre AS carrera__nombre
FROM usuario u
LEFT JOIN carrera c ON c.id = u.carrera_id;

-- V28 | Auditoría del sistema con el usuario que hizo cada acción
CREATE OR REPLACE VIEW v_bitacora WITH (security_invoker = true) AS
SELECT b.id, b.usuario_id, b.accion, b.entidad, b.entidad_id, b.detalle, b.fecha,
       u.nombres AS usuario__nombres, u.apellidos AS usuario__apellidos, u.correo AS usuario__correo
FROM bitacora b
LEFT JOIN usuario u ON u.id = b.usuario_id;

-- ---------------------------------------------------------------------
-- PERMISOS: nada de esto se expone por la API pública de Supabase
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_rol    TEXT;
    v_objeto TEXT;
BEGIN
    FOR v_rol IN
        SELECT 'PUBLIC'
        UNION ALL
        SELECT quote_ident(rolname) FROM pg_roles WHERE rolname IN ('anon', 'authenticated')
    LOOP
        FOREACH v_objeto IN ARRAY ARRAY['v_practica_detalle', 'v_plan_actividad', 'v_documento_actual', 'v_formato',
                                'v_tutor_academico_activo', 'v_periodo', 'v_practica_completa',
                                'v_requisito_carrera', 'v_carrera', 'v_coordinador_activo', 'v_imprevisto',
                                'v_resolucion', 'v_visita', 'v_memo', 'v_matriz_practica', 'v_empresa', 'v_convenio',
                                'v_tutor_laboral', 'v_documento_revision', 'v_memo_estudiantes',
                                'v_solicitud_correccion', 'v_notificacion', 'v_formato_cargado', 'v_feriado',
                                'v_facultad', 'v_carrera_detalle', 'v_usuario', 'v_bitacora'] LOOP
            EXECUTE format('REVOKE ALL ON %I FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
