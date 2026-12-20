-- =====================================================================
-- 17_limpieza.sql
-- Elimina de las bases ya instaladas los programables del modelo anterior
-- (convocatoria, vacante, inscripcion, asignacion, evaluacion) que ya no usa
-- nadie, y quita el permiso público a los 7 antiguos que se conservan.
-- Ejecutar al final, después de los archivos 01 a 16: los disparadores y
-- cursores adaptados están en 02_disparadores.sql y 03_cursores.sql.
-- Sin CASCADE: si algo todavía depende de un objeto, falla y no cambia nada.
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- Disparadores de las tablas anteriores y sus funciones
-- ---------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_inscripcion_validar        ON inscripcion;
DROP TRIGGER IF EXISTS inscripcion_fecha_fija_trg     ON inscripcion;
DROP TRIGGER IF EXISTS trg_verificacion_calcular      ON verificacion;
DROP TRIGGER IF EXISTS trg_asignacion_hay_vacante     ON asignacion;
DROP TRIGGER IF EXISTS trg_asignacion_requiere_cumple ON asignacion;
DROP TRIGGER IF EXISTS trg_asignacion_reubicar        ON asignacion;
DROP TRIGGER IF EXISTS trg_asignacion_bitacora        ON asignacion;
DROP TRIGGER IF EXISTS trg_evaluacion_validar         ON evaluacion;
DROP TRIGGER IF EXISTS convocatoria_valida_trg        ON convocatoria;
-- Impedía cambiar las fechas de un período por convocatorias que ya no se ven en el sistema.
DROP TRIGGER IF EXISTS periodo_fechas_validas_trg     ON periodo;

DROP FUNCTION IF EXISTS tf_inscripcion_validar();
DROP FUNCTION IF EXISTS inscripcion_fecha_fija();
DROP FUNCTION IF EXISTS tf_verificacion_calcular();
DROP FUNCTION IF EXISTS tf_asignacion_hay_vacante();
DROP FUNCTION IF EXISTS tf_asignacion_requiere_cumple();
DROP FUNCTION IF EXISTS tf_asignacion_reubicar();
DROP FUNCTION IF EXISTS tf_asignacion_bitacora();
DROP FUNCTION IF EXISTS tf_evaluacion_validar();
DROP FUNCTION IF EXISTS convocatoria_valida();
DROP FUNCTION IF EXISTS periodo_fechas_validas();

-- ---------------------------------------------------------------------
-- Procedimientos
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_crear_convocatoria;
DROP PROCEDURE IF EXISTS sp_registrar_vacante;
DROP PROCEDURE IF EXISTS sp_inscribir_estudiante;
DROP PROCEDURE IF EXISTS sp_verificar_inscripcion;
DROP PROCEDURE IF EXISTS sp_asignar_estudiante;
DROP PROCEDURE IF EXISTS sp_reubicar_estudiante;
DROP PROCEDURE IF EXISTS sp_registrar_evaluacion;
DROP PROCEDURE IF EXISTS sp_registrar_empresa_con_convenio;   -- ahora sp_guardar_empresa y sp_guardar_convenio

-- ---------------------------------------------------------------------
-- Cursores que cambiaron de nombre o de parámetros al adaptarse
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS cur_inscritos_sin_verificar(INTEGER);    -- ahora cur_documentos_sin_revisar
DROP FUNCTION IF EXISTS cur_proponer_reubicacion(INTEGER);       -- ahora cur_proponer_lugares
DROP FUNCTION IF EXISTS cur_recordatorio_inscripcion(INTEGER);   -- ahora cur_recordatorio_estudiantes
DROP FUNCTION IF EXISTS cur_ranking_empresas_evaluacion();       -- ahora cur_ranking_empresas_visitas
DROP FUNCTION IF EXISTS cur_empresas_de_ciudad(TEXT);            -- ahora recibe también el período

-- ---------------------------------------------------------------------
-- Vistas
-- ---------------------------------------------------------------------
DROP VIEW IF EXISTS v_vacantes_disponibles;
DROP VIEW IF EXISTS v_inscripciones_ordenadas;
DROP VIEW IF EXISTS v_estado_estudiante;
DROP VIEW IF EXISTS v_asignaciones_vigentes;
DROP VIEW IF EXISTS v_pendientes_reubicar;
DROP VIEW IF EXISTS v_evaluaciones_detalle;
DROP VIEW IF EXISTS v_resumen_convocatoria;
DROP VIEW IF EXISTS v_convocatoria;
DROP VIEW IF EXISTS v_empresas_convenio;
DROP VIEW IF EXISTS v_carrera_facultad;   -- ahora v_carrera_detalle
DROP VIEW IF EXISTS v_bitacora_detalle;   -- ahora v_bitacora

-- ---------------------------------------------------------------------
-- Funciones
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS fn_empresas_con_vacantes;
DROP FUNCTION IF EXISTS fn_vacantes_disponibles;
DROP FUNCTION IF EXISTS fn_vacantes_ocupadas;
DROP FUNCTION IF EXISTS fn_estado_convocatoria;
DROP FUNCTION IF EXISTS fn_cumple_minimo;
DROP FUNCTION IF EXISTS fn_posicion_inscripcion;
DROP FUNCTION IF EXISTS fn_promedio_evaluacion;
DROP FUNCTION IF EXISTS fn_convenio_vigente;
DROP FUNCTION IF EXISTS fn_periodo_activo;

-- ---------------------------------------------------------------------
-- PERMISOS: los 7 antiguos que se conservan no se exponen por la API pública de Supabase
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
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_validar_cedula', 'sp_registrar_estudiante', 'sp_activar_periodo',
                                'tf_usuario_validar_cedula', 'tf_usuario_normalizar', 'tf_solicitud_resolver',
                                'usuario_datos_fijos')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
