-- =====================================================================
-- 11_sesion_periodo.sql
-- Sesión, período, auditoría y reenvío de correos, usados por todos los
-- roles (core/auth.py y core/utils.py): 1 vista, 1 función y 4 procedimientos.
-- Requiere sql/08_flujo_practicas_laborales.sql y 10_estudiante.sql
-- (sp_registrar_notificacion). Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- V01 | Períodos académicos
CREATE OR REPLACE VIEW v_periodo WITH (security_invoker = true) AS
SELECT id, nombre, fecha_inicio, fecha_fin, estado, creado_en
FROM periodo;

-- F01 | Usuario activo de una sesión vigente (sin la contraseña cifrada).
--       El token se compara como bpchar para usar la clave primaria CHAR(64).
CREATE OR REPLACE FUNCTION fn_usuario_sesion(p_token TEXT)
RETURNS TABLE (id INTEGER, cedula TEXT, nombres VARCHAR, apellidos VARCHAR, correo VARCHAR, rol VARCHAR,
               carrera_id INTEGER, ciudad VARCHAR, sector VARCHAR, activo BOOLEAN, creado_en TIMESTAMPTZ)
LANGUAGE sql STABLE AS $$
    SELECT u.id, u.cedula::TEXT, u.nombres, u.apellidos, u.correo, u.rol,
           u.carrera_id, u.ciudad, u.sector, u.activo, u.creado_en
    FROM sesion s
    JOIN usuario u ON u.id = s.usuario_id
    WHERE s.token = p_token::bpchar
      AND s.expira_en > now()
      AND u.activo;
$$;

-- P01 | Deja constancia de una acción en la auditoría
CREATE OR REPLACE PROCEDURE sp_registrar_bitacora(
    p_usuario_id INTEGER, p_accion TEXT, p_entidad TEXT, p_entidad_id INTEGER, p_detalle TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle, fecha)
    VALUES (p_usuario_id, p_accion, p_entidad, p_entidad_id, p_detalle, now());
END;
$$;

-- P02 | Crea la sesión y registra el ingreso
CREATE OR REPLACE PROCEDURE sp_crear_sesion(
    p_token TEXT, p_usuario_id INTEGER, p_expira_en TIMESTAMPTZ, p_detalle TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO sesion (token, usuario_id, creada_en, expira_en)
    VALUES (p_token, p_usuario_id, now(), p_expira_en);
    CALL sp_registrar_bitacora(p_usuario_id, 'LOGIN', 'sesion', p_usuario_id, p_detalle);
END;
$$;

-- P03 | Elimina la sesión y, si existía, registra la salida
CREATE OR REPLACE PROCEDURE sp_cerrar_sesion(p_token TEXT, p_detalle TEXT)
LANGUAGE plpgsql AS $$
DECLARE
    v_usuario INTEGER;
BEGIN
    DELETE FROM sesion WHERE token = p_token::bpchar RETURNING usuario_id INTO v_usuario;
    IF FOUND THEN
        CALL sp_registrar_bitacora(v_usuario, 'LOGOUT', 'sesion', v_usuario, p_detalle);
    END IF;
END;
$$;

-- P04 | Guarda el resultado de reenviar un correo y suma un reintento
CREATE OR REPLACE PROCEDURE sp_reenviar_notificacion(
    p_notificacion_id INTEGER, p_estado TEXT, p_error TEXT,
    INOUT p_reintentos INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE notificacion
       SET estado = p_estado, error = p_error, reintentos = reintentos + 1
     WHERE id = p_notificacion_id
    RETURNING reintentos INTO p_reintentos;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La notificación seleccionada no existe.';
    END IF;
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
        EXECUTE format('REVOKE ALL ON v_periodo FROM %s', v_rol);
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_usuario_sesion', 'sp_registrar_bitacora', 'sp_crear_sesion',
                                'sp_cerrar_sesion', 'sp_reenviar_notificacion')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
