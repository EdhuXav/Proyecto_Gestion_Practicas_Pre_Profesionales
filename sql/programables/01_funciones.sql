-- =====================================================================
-- 01_funciones.sql
-- Validación de la cédula, usada por los disparadores, los cursores y los procedimientos.
-- Las demás funciones del sistema están en los archivos 10 a 16, por módulo.
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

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
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_validar_cedula')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
