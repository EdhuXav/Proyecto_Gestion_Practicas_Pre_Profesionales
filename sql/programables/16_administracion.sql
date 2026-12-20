-- =====================================================================
-- 16_administracion.sql
-- Inicio de sesión, períodos, carreras, usuarios y auditoría (core/views.py).
-- 4 vistas, 4 funciones y 9 procedimientos.
-- Requiere 02_disparadores.sql, 05_procedimientos.sql (sp_registrar_estudiante y
-- sp_activar_periodo) y los archivos 10 a 15.
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- VISTAS (security_invoker: respetan el RLS de las tablas).
-- Las columnas relacion__campo permiten cargar la fila en los modelos (core/bd.py).
-- ---------------------------------------------------------------------

-- V01 | Facultades
CREATE OR REPLACE VIEW v_facultad WITH (security_invoker = true) AS
SELECT id, nombre
FROM facultad;

-- V02 | Carreras con su facultad y los requisitos para hacer prácticas.
--       Sin requisitos registrados, semestre_minimo es NULL.
CREATE OR REPLACE VIEW v_carrera_detalle WITH (security_invoker = true) AS
SELECT c.id, c.nombre, c.facultad_id, f.nombre AS facultad__nombre,
       r.siglas, r.semestre_minimo, r.asignatura, r.horas_totales
FROM carrera c
JOIN facultad f               ON f.id = c.facultad_id
LEFT JOIN requisito_carrera r ON r.carrera_id = c.id;

-- V03 | Usuarios con su carrera. No incluye la contraseña cifrada.
CREATE OR REPLACE VIEW v_usuario WITH (security_invoker = true) AS
SELECT u.id, u.cedula::TEXT AS cedula, u.nombres, u.apellidos, u.correo, u.rol, u.carrera_id,
       u.ciudad, u.sector, u.activo, u.creado_en, c.nombre AS carrera__nombre
FROM usuario u
LEFT JOIN carrera c ON c.id = u.carrera_id;

-- V04 | Auditoría del sistema con el usuario que hizo cada acción
CREATE OR REPLACE VIEW v_bitacora WITH (security_invoker = true) AS
SELECT b.id, b.usuario_id, b.accion, b.entidad, b.entidad_id, b.detalle, b.fecha,
       u.nombres AS usuario__nombres, u.apellidos AS usuario__apellidos, u.correo AS usuario__correo
FROM bitacora b
LEFT JOIN usuario u ON u.id = b.usuario_id;

-- ---------------------------------------------------------------------
-- FUNCIONES
-- ---------------------------------------------------------------------

-- F01 | Datos para iniciar sesión. Es la única que devuelve la contraseña cifrada.
CREATE OR REPLACE FUNCTION fn_usuario_acceso(p_correo TEXT)
RETURNS TABLE (id INTEGER, rol TEXT, activo BOOLEAN, password_hash TEXT)
LANGUAGE sql STABLE AS $$
    SELECT u.id, u.rol::TEXT, u.activo, u.password_hash
    FROM usuario u
    WHERE lower(u.correo) = lower(p_correo);
$$;

-- F02 | Usuarios que contienen el texto en su nombre, cédula o correo. El texto se busca tal cual:
--       % y _ no son comodines. Vacío o NULL significa sin filtro.
CREATE OR REPLACE FUNCTION fn_buscar_usuarios(p_texto TEXT, p_rol TEXT, p_activo BOOLEAN)
RETURNS SETOF v_usuario
LANGUAGE sql STABLE AS $$
    SELECT v.*
    FROM v_usuario v
    WHERE (coalesce(p_texto, '') = ''
           OR strpos(upper(v.nombres), upper(p_texto)) > 0
           OR strpos(upper(v.apellidos), upper(p_texto)) > 0
           OR strpos(v.cedula, p_texto) > 0
           OR strpos(upper(v.correo), upper(p_texto)) > 0)
      AND (p_rol IS NULL OR v.rol = p_rol)
      AND (p_activo IS NULL OR v.activo = p_activo);
$$;

-- F03 | Auditoría filtrada por texto, acción y entidad, con las mismas reglas
CREATE OR REPLACE FUNCTION fn_buscar_bitacora(p_texto TEXT, p_accion TEXT, p_entidad TEXT)
RETURNS SETOF v_bitacora
LANGUAGE sql STABLE AS $$
    SELECT v.*
    FROM v_bitacora v
    WHERE (coalesce(p_texto, '') = ''
           OR strpos(upper(v.usuario__nombres), upper(p_texto)) > 0
           OR strpos(upper(v.usuario__apellidos), upper(p_texto)) > 0
           OR strpos(upper(v.usuario__correo), upper(p_texto)) > 0
           OR strpos(upper(v.accion), upper(p_texto)) > 0
           OR strpos(upper(v.entidad), upper(p_texto)) > 0
           OR strpos(upper(v.detalle), upper(p_texto)) > 0)
      AND (coalesce(p_accion, '') = '' OR upper(v.accion) = upper(p_accion))
      AND (coalesce(p_entidad, '') = '' OR upper(v.entidad) = upper(p_entidad));
$$;

-- F04 | Cantidad de estudiantes habilitados en cada período
CREATE OR REPLACE FUNCTION fn_practicas_por_periodo()
RETURNS TABLE (periodo_id INTEGER, estudiantes BIGINT)
LANGUAGE sql STABLE AS $$
    SELECT p.periodo_id, count(*)
    FROM practica p
    GROUP BY p.periodo_id;
$$;

-- ---------------------------------------------------------------------
-- PROCEDIMIENTOS
-- ---------------------------------------------------------------------

-- P01 | Cambia el estado de un período. Para activarlo usa sp_activar_periodo, que cierra el anterior.
CREATE OR REPLACE PROCEDURE sp_cambiar_estado_periodo(p_periodo_id INTEGER, p_estado TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_estado = 'activo' THEN
        CALL sp_activar_periodo(p_periodo_id);
        RETURN;
    END IF;
    UPDATE periodo SET estado = p_estado WHERE id = p_periodo_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El período seleccionado no existe.';
    END IF;
END;
$$;

-- P02 | Crea un período y, si se pide, lo activa
CREATE OR REPLACE PROCEDURE sp_crear_periodo(
    p_nombre TEXT, p_fecha_inicio DATE, p_fecha_fin DATE, p_estado TEXT, INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO periodo (nombre, fecha_inicio, fecha_fin, estado)
    VALUES (p_nombre, p_fecha_inicio, p_fecha_fin, CASE p_estado WHEN 'activo' THEN 'planificado' ELSE p_estado END)
    RETURNING id INTO p_id;
    IF p_estado = 'activo' THEN
        CALL sp_activar_periodo(p_id);
    END IF;
END;
$$;

-- P03 | Actualiza un período que no esté cerrado
CREATE OR REPLACE PROCEDURE sp_actualizar_periodo(
    p_periodo_id INTEGER, p_nombre TEXT, p_fecha_inicio DATE, p_fecha_fin DATE, p_estado TEXT)
LANGUAGE plpgsql AS $$
DECLARE
    v_estado TEXT;
BEGIN
    SELECT estado INTO v_estado FROM periodo WHERE id = p_periodo_id FOR NO KEY UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El período seleccionado no existe.';
    END IF;
    IF v_estado = 'cerrado' THEN
        RAISE EXCEPTION 'El período está cerrado: solo se puede consultar.';
    END IF;
    UPDATE periodo
       SET nombre = p_nombre, fecha_inicio = p_fecha_inicio, fecha_fin = p_fecha_fin
     WHERE id = p_periodo_id;
    IF p_estado <> v_estado THEN
        CALL sp_cambiar_estado_periodo(p_periodo_id, p_estado);
    END IF;
END;
$$;

-- P04 | Crea una facultad
CREATE OR REPLACE PROCEDURE sp_crear_facultad(p_nombre TEXT, INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO facultad (nombre) VALUES (p_nombre) RETURNING id INTO p_id;
END;
$$;

-- P05 | Crea una carrera con sus requisitos.
--       min_asignaturas es del modelo antiguo: la tabla lo exige, pero ya no se usa.
CREATE OR REPLACE PROCEDURE sp_crear_carrera(
    p_facultad_id INTEGER, p_nombre TEXT, p_siglas TEXT, p_semestre_minimo INTEGER, p_asignatura TEXT,
    p_horas_totales INTEGER, INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO carrera (facultad_id, nombre, min_asignaturas)
    VALUES (p_facultad_id, p_nombre, 1)
    RETURNING id INTO p_id;
    INSERT INTO requisito_carrera (carrera_id, siglas, semestre_minimo, asignatura, horas_totales)
    VALUES (p_id, p_siglas, p_semestre_minimo, p_asignatura, p_horas_totales);
END;
$$;

-- P06 | Actualiza una carrera y sus requisitos; los crea si no tenía
CREATE OR REPLACE PROCEDURE sp_actualizar_carrera(
    p_carrera_id INTEGER, p_facultad_id INTEGER, p_nombre TEXT, p_siglas TEXT, p_semestre_minimo INTEGER,
    p_asignatura TEXT, p_horas_totales INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE carrera SET nombre = p_nombre, facultad_id = p_facultad_id WHERE id = p_carrera_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La carrera seleccionada no existe.';
    END IF;
    INSERT INTO requisito_carrera (carrera_id, siglas, semestre_minimo, asignatura, horas_totales)
    VALUES (p_carrera_id, p_siglas, p_semestre_minimo, p_asignatura, p_horas_totales)
    ON CONFLICT (carrera_id) DO UPDATE
       SET siglas = excluded.siglas, semestre_minimo = excluded.semestre_minimo,
           asignatura = excluded.asignatura, horas_totales = excluded.horas_totales;
END;
$$;

-- P07 | Crea una cuenta de cualquier rol (los disparadores de usuario validan y normalizan)
CREATE OR REPLACE PROCEDURE sp_crear_usuario(
    p_cedula TEXT, p_nombres TEXT, p_apellidos TEXT, p_correo TEXT, p_password_hash TEXT, p_rol TEXT,
    p_carrera_id INTEGER, p_ciudad TEXT, p_sector TEXT, INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol, carrera_id, ciudad, sector)
    VALUES (p_cedula, p_nombres, p_apellidos, p_correo, p_password_hash, p_rol, p_carrera_id, p_ciudad, p_sector)
    RETURNING id INTO p_id;
END;
$$;

-- P08 | Actualiza una cuenta. Sin p_password_hash conserva la contraseña. usuario_datos_fijos_trg
--       rechaza los cambios de cédula, nombres, apellidos y carrera.
CREATE OR REPLACE PROCEDURE sp_actualizar_usuario(
    p_usuario_id INTEGER, p_cedula TEXT, p_nombres TEXT, p_apellidos TEXT, p_correo TEXT, p_password_hash TEXT,
    p_rol TEXT, p_carrera_id INTEGER, p_ciudad TEXT, p_sector TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE usuario
       SET cedula = p_cedula, nombres = p_nombres, apellidos = p_apellidos, correo = p_correo, rol = p_rol,
           carrera_id = p_carrera_id, ciudad = p_ciudad, sector = p_sector,
           password_hash = coalesce(p_password_hash, password_hash)
     WHERE id = p_usuario_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El usuario seleccionado no existe.';
    END IF;
END;
$$;

-- P09 | Activa o desactiva una cuenta y devuelve cómo quedó
CREATE OR REPLACE PROCEDURE sp_cambiar_estado_usuario(p_usuario_id INTEGER, INOUT p_activo BOOLEAN DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE usuario SET activo = NOT activo WHERE id = p_usuario_id RETURNING activo INTO p_activo;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El usuario seleccionado no existe.';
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
        EXECUTE format('REVOKE ALL ON v_facultad, v_carrera_detalle, v_usuario, v_bitacora FROM %s', v_rol);
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_usuario_acceso', 'fn_buscar_usuarios', 'fn_buscar_bitacora',
                                'fn_practicas_por_periodo', 'sp_cambiar_estado_periodo', 'sp_crear_periodo',
                                'sp_actualizar_periodo', 'sp_crear_facultad', 'sp_crear_carrera',
                                'sp_actualizar_carrera', 'sp_crear_usuario', 'sp_actualizar_usuario',
                                'sp_cambiar_estado_usuario')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
