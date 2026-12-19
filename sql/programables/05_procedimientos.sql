-- =====================================================================
-- 05_procedimientos.sql
-- 10 procedimientos almacenados
-- Plataforma de asignación y evaluación de prácticas preprofesionales
-- Se ejecuta en PostgreSQL (editor SQL de Supabase) después de 00_datos_prueba.sql.
-- Orden de ejecución: 01, 02, 03, 04, 05 y luego 06_pruebas.sql.
-- =====================================================================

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
-- P02 | Procedimiento almacenado: sp_registrar_empresa_con_convenio
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_registrar_empresa_con_convenio(
    p_nombre TEXT, p_ruc TEXT, p_ciudad TEXT, p_sector TEXT, p_responsable TEXT,
    p_inicio DATE, p_fin DATE,
    INOUT p_empresa_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_fin < p_inicio THEN
        RAISE EXCEPTION 'La fecha de fin del convenio no puede ser anterior a la de inicio.';
    END IF;

    INSERT INTO empresa (nombre, ruc, ciudad, sector, responsable_laboral)
    VALUES (p_nombre, p_ruc, p_ciudad, p_sector, p_responsable)
    RETURNING id INTO p_empresa_id;

    INSERT INTO convenio (empresa_id, fecha_inicio, fecha_fin)
    VALUES (p_empresa_id, p_inicio, p_fin);

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (NULL, 'CREAR', 'empresa', p_empresa_id, 'Empresa registrada con convenio ' || p_inicio || ' a ' || p_fin);
END;
$$;

-- ---------------------------------------------------------------------
-- P03 | Procedimiento almacenado: sp_crear_convocatoria
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_crear_convocatoria(
    p_periodo_id INTEGER, p_nombre TEXT, p_apertura TIMESTAMPTZ, p_cierre TIMESTAMPTZ,
    p_carreras INTEGER[],
    INOUT p_convocatoria_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_carreras IS NULL OR cardinality(p_carreras) = 0 THEN
        RAISE EXCEPTION 'Seleccione al menos una carrera que pueda participar.';
    END IF;

    INSERT INTO convocatoria (periodo_id, nombre, apertura, cierre)
    VALUES (p_periodo_id, p_nombre, p_apertura, p_cierre)
    RETURNING id INTO p_convocatoria_id;

    INSERT INTO convocatoria_carrera (convocatoria_id, carrera_id)
    SELECT p_convocatoria_id, unnest(p_carreras);

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (NULL, 'CREAR', 'convocatoria', p_convocatoria_id, 'Convocatoria ' || p_nombre);
END;
$$;

-- ---------------------------------------------------------------------
-- P04 | Procedimiento almacenado: sp_registrar_vacante
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_registrar_vacante(
    p_convocatoria_id INTEGER, p_empresa_id INTEGER, p_cantidad INTEGER)
LANGUAGE plpgsql AS $$
DECLARE
    v_conv     convocatoria%ROWTYPE;
    v_ocupadas INTEGER;
BEGIN
    IF p_cantidad < 0 THEN
        RAISE EXCEPTION 'La cantidad de vacantes no puede ser negativa.';
    END IF;

    SELECT * INTO v_conv FROM convocatoria WHERE id = p_convocatoria_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La convocatoria % no existe.', p_convocatoria_id;
    END IF;
    IF fn_estado_convocatoria(v_conv.apertura, v_conv.cierre) = 'cerrada' THEN
        RAISE EXCEPTION 'La convocatoria "%" está cerrada y no admite cambios de vacantes.', v_conv.nombre;
    END IF;

    v_ocupadas := fn_vacantes_ocupadas(p_convocatoria_id, p_empresa_id);
    IF p_cantidad < v_ocupadas THEN
        RAISE EXCEPTION 'No se pueden registrar % vacantes: ya hay % ocupadas.', p_cantidad, v_ocupadas;
    END IF;

    INSERT INTO vacante (convocatoria_id, empresa_id, cantidad)
    VALUES (p_convocatoria_id, p_empresa_id, p_cantidad)
    ON CONFLICT (convocatoria_id, empresa_id) DO UPDATE SET cantidad = EXCLUDED.cantidad;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (NULL, 'VACANTES', 'vacante', p_empresa_id,
            format('Convocatoria %s - empresa %s - cantidad %s', p_convocatoria_id, p_empresa_id, p_cantidad));
END;
$$;

-- ---------------------------------------------------------------------
-- P05 | Procedimiento almacenado: sp_inscribir_estudiante
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_inscribir_estudiante(
    p_estudiante_id INTEGER, p_convocatoria_id INTEGER, p_empresa_id INTEGER,
    INOUT p_inscripcion_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO inscripcion (convocatoria_id, estudiante_id, empresa_id)
    VALUES (p_convocatoria_id, p_estudiante_id, p_empresa_id)
    RETURNING id INTO p_inscripcion_id;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_estudiante_id, 'INSCRIBIR', 'inscripcion', p_inscripcion_id,
            format('Convocatoria %s - empresa %s', p_convocatoria_id, p_empresa_id));
END;
$$;

-- ---------------------------------------------------------------------
-- P06 | Procedimiento almacenado: sp_verificar_inscripcion
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_verificar_inscripcion(
    p_inscripcion_id INTEGER, p_aprobadas INTEGER, p_verificador INTEGER,
    p_observaciones TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_cumple BOOLEAN;
BEGIN
    INSERT INTO verificacion (inscripcion_id, asignaturas_aprobadas, verificado_por, observaciones)
    VALUES (p_inscripcion_id, p_aprobadas, p_verificador, p_observaciones)
    RETURNING cumple INTO v_cumple;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_verificador, 'VERIFICAR', 'inscripcion', p_inscripcion_id,
            format('Aprobadas: %s - cumple: %s', p_aprobadas, v_cumple));
END;
$$;

-- ---------------------------------------------------------------------
-- P07 | Procedimiento almacenado: sp_asignar_estudiante
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_asignar_estudiante(
    p_inscripcion_id INTEGER, p_empresa_id INTEGER, p_usuario_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM inscripcion WHERE id = p_inscripcion_id) THEN
        RAISE EXCEPTION 'La inscripción % no existe.', p_inscripcion_id;
    END IF;

    INSERT INTO asignacion (inscripcion_id, empresa_id, tipo, asignado_por)
    VALUES (p_inscripcion_id, p_empresa_id, 'asignacion', p_usuario_id);
END;
$$;

-- ---------------------------------------------------------------------
-- P08 | Procedimiento almacenado: sp_reubicar_estudiante
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_reubicar_estudiante(
    p_inscripcion_id INTEGER, p_empresa_nueva INTEGER, p_motivo TEXT, p_usuario_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_motivo IS NULL OR btrim(p_motivo) = '' THEN
        RAISE EXCEPTION 'Debe indicar el motivo de la reubicación.';
    END IF;

    INSERT INTO asignacion (inscripcion_id, empresa_id, tipo, motivo, asignado_por)
    VALUES (p_inscripcion_id, p_empresa_nueva, 'reubicacion', p_motivo, p_usuario_id);
END;
$$;

-- ---------------------------------------------------------------------
-- P09 | Procedimiento almacenado: sp_registrar_evaluacion
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_registrar_evaluacion(
    p_asignacion_id INTEGER, p_valoracion TEXT, p_fecha DATE, p_observaciones TEXT, p_usuario_id INTEGER)
LANGUAGE plpgsql AS $$
DECLARE
    v_id INTEGER;
BEGIN
    INSERT INTO evaluacion (asignacion_id, valoracion, fecha, observaciones, registrada_por)
    VALUES (p_asignacion_id, p_valoracion, p_fecha, p_observaciones, p_usuario_id)
    RETURNING id INTO v_id;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'EVALUAR', 'evaluacion', v_id, 'Valoración: ' || p_valoracion);
END;
$$;

-- ---------------------------------------------------------------------
-- P10 | Procedimiento almacenado: sp_activar_periodo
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