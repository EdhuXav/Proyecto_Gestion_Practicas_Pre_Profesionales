-- =====================================================================
-- 01_funciones.sql
-- 10 funciones definidas por el usuario
-- Plataforma de asignación y evaluación de prácticas preprofesionales
-- Se ejecuta en PostgreSQL (editor SQL de Supabase) después de 00_datos_prueba.sql.
-- Orden de ejecución: 01, 02, 03, 04, 05 y luego 06_pruebas.sql.
-- =====================================================================

-- ---------------------------------------------------------------------
-- F01 | Función: fn_validar_cedula
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_validar_cedula(p_cedula TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    v_provincia INTEGER;
    v_suma      INTEGER := 0;
    v_producto  INTEGER;
    i           INTEGER;
BEGIN
    IF p_cedula IS NULL OR p_cedula !~ '^[0-9]{10}$' THEN
        RETURN FALSE;
    END IF;
    v_provincia := substr(p_cedula, 1, 2)::INTEGER;
    IF NOT (v_provincia BETWEEN 1 AND 24 OR v_provincia = 30) THEN
        RETURN FALSE;
    END IF;
    IF substr(p_cedula, 3, 1)::INTEGER >= 6 THEN
        RETURN FALSE;
    END IF;
    FOR i IN 1..9 LOOP
        v_producto := substr(p_cedula, i, 1)::INTEGER * CASE WHEN i % 2 = 1 THEN 2 ELSE 1 END;
        IF v_producto > 9 THEN
            v_producto := v_producto - 9;
        END IF;
        v_suma := v_suma + v_producto;
    END LOOP;
    RETURN (10 - v_suma % 10) % 10 = substr(p_cedula, 10, 1)::INTEGER;
END;
$$;

-- ---------------------------------------------------------------------
-- F02 | Función: fn_estado_convocatoria
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_estado_convocatoria(p_apertura TIMESTAMPTZ, p_cierre TIMESTAMPTZ)
RETURNS TEXT
LANGUAGE sql STABLE AS $$
    SELECT CASE
               WHEN now() < p_apertura THEN 'programada'
               WHEN now() <= p_cierre  THEN 'abierta'
               ELSE 'cerrada'
           END;
$$;

-- ---------------------------------------------------------------------
-- F03 | Función: fn_convenio_vigente
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_convenio_vigente(p_empresa_id INTEGER, p_fecha DATE DEFAULT current_date)
RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1
        FROM convenio c
        WHERE c.empresa_id = p_empresa_id
          AND p_fecha BETWEEN c.fecha_inicio AND c.fecha_fin
    );
$$;

-- ---------------------------------------------------------------------
-- F04 | Función: fn_vacantes_ocupadas
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_vacantes_ocupadas(p_convocatoria_id INTEGER, p_empresa_id INTEGER)
RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT count(*)::INTEGER
    FROM asignacion a
    JOIN inscripcion i ON i.id = a.inscripcion_id
    WHERE a.vigente
      AND a.empresa_id = p_empresa_id
      AND i.convocatoria_id = p_convocatoria_id;
$$;

-- ---------------------------------------------------------------------
-- F05 | Función: fn_vacantes_disponibles
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_vacantes_disponibles(p_convocatoria_id INTEGER, p_empresa_id INTEGER)
RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT GREATEST(
        COALESCE((SELECT v.cantidad
                  FROM vacante v
                  WHERE v.convocatoria_id = p_convocatoria_id
                    AND v.empresa_id = p_empresa_id), 0)
        - fn_vacantes_ocupadas(p_convocatoria_id, p_empresa_id), 0);
$$;

-- ---------------------------------------------------------------------
-- F06 | Función: fn_cumple_minimo
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_cumple_minimo(p_estudiante_id INTEGER, p_aprobadas INTEGER)
RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$
    SELECT p_aprobadas >= c.min_asignaturas
    FROM usuario u
    JOIN carrera c ON c.id = u.carrera_id
    WHERE u.id = p_estudiante_id;
$$;

-- ---------------------------------------------------------------------
-- F07 | Función: fn_posicion_inscripcion
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_posicion_inscripcion(p_inscripcion_id INTEGER)
RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT count(*)::INTEGER
    FROM inscripcion i
    JOIN inscripcion r ON r.convocatoria_id = i.convocatoria_id
                      AND r.empresa_id = i.empresa_id
                      AND (r.fecha_hora, r.id) <= (i.fecha_hora, i.id)
    WHERE i.id = p_inscripcion_id;
$$;

-- ---------------------------------------------------------------------
-- F08 | Función: fn_empresas_con_vacantes
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_empresas_con_vacantes(p_convocatoria_id INTEGER)
RETURNS TABLE (empresa_id INTEGER, nombre_empresa TEXT, ciudad_empresa TEXT, disponibles INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT e.id, e.nombre::TEXT, e.ciudad::TEXT,
           fn_vacantes_disponibles(v.convocatoria_id, e.id)
    FROM vacante v
    JOIN empresa e ON e.id = v.empresa_id
    WHERE v.convocatoria_id = p_convocatoria_id
      AND fn_convenio_vigente(e.id)
      AND fn_vacantes_disponibles(v.convocatoria_id, e.id) > 0
    ORDER BY e.ciudad, e.nombre;
$$;

-- ---------------------------------------------------------------------
-- F09 | Función: fn_periodo_activo
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_periodo_activo()
RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT id FROM periodo WHERE estado = 'activo';
$$;

-- ---------------------------------------------------------------------
-- F10 | Función: fn_promedio_evaluacion
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_promedio_evaluacion(p_asignacion_id INTEGER)
RETURNS NUMERIC
LANGUAGE sql STABLE AS $$
    SELECT round(avg(CASE valoracion
                         WHEN 'muy bueno' THEN 5
                         WHEN 'bueno'     THEN 4
                         WHEN 'regular'   THEN 3
                         WHEN 'malo'      THEN 2
                         WHEN 'muy malo'  THEN 1
                     END), 2)
    FROM evaluacion
    WHERE asignacion_id = p_asignacion_id;
$$;