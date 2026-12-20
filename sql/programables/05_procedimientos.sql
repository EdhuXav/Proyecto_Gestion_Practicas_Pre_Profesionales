-- =====================================================================
-- 05_procedimientos.sql
-- Registro de estudiantes y activación de períodos (core/views.py y 16_administracion.sql).
-- Los demás procedimientos del sistema están en los archivos 10 a 16, por módulo.
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- P01 | Procedimiento almacenado: sp_registrar_estudiante
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_registrar_estudiante(
    p_cedula TEXT, p_nombres TEXT, p_apellidos TEXT, p_correo TEXT, p_password_hash TEXT,
    p_carrera_id INTEGER, p_ciudad TEXT, p_sector TEXT,
    INOUT p_usuario_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM carrera WHERE id = p_carrera_id) THEN
        RAISE EXCEPTION 'La carrera % no existe.', p_carrera_id;
    END IF;

    INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol, carrera_id, ciudad, sector)
    VALUES (p_cedula, p_nombres, p_apellidos, p_correo, p_password_hash, 'estudiante',
            p_carrera_id, p_ciudad, p_sector)
    RETURNING id INTO p_usuario_id;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'REGISTRO', 'usuario', p_usuario_id, 'Registro de estudiante');
END;
$$;

-- ---------------------------------------------------------------------
-- P02 | Procedimiento almacenado: sp_activar_periodo
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_activar_periodo(p_periodo_id INTEGER)
LANGUAGE plpgsql AS $$
DECLARE
    v_estado TEXT;
BEGIN
    SELECT estado INTO v_estado FROM periodo WHERE id = p_periodo_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El período % no existe.', p_periodo_id;
    END IF;
    IF v_estado = 'cerrado' THEN
        RAISE EXCEPTION 'Un período cerrado no puede volver a activarse.';
    END IF;

    UPDATE periodo SET estado = 'cerrado' WHERE estado = 'activo' AND id <> p_periodo_id;
    UPDATE periodo SET estado = 'activo'  WHERE id = p_periodo_id;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (NULL, 'ACTIVAR', 'periodo', p_periodo_id, 'Período activado');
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
              AND p.proname IN ('sp_registrar_estudiante', 'sp_activar_periodo')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
