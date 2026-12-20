-- =====================================================================
-- 14_tutoria.sql
-- Módulos de la tutora de prácticas y del coordinador de área
-- (core/views_tutoria.py): empresas, convenios, tutores laborales,
-- asignación, documentos, memos y seguimiento.
-- 5 vistas, 7 funciones y 11 procedimientos.
-- Requiere 10_estudiante.sql, 11_sesion_periodo.sql, 12_flujo.sql y
-- 13_comunes.sql. Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- VISTAS (security_invoker: respetan el RLS de las tablas).
-- Las columnas relacion__campo permiten cargar la fila en los modelos (core/bd.py).
-- ---------------------------------------------------------------------

-- V01 | Empresas y departamentos internos
CREATE OR REPLACE VIEW v_empresa WITH (security_invoker = true) AS
SELECT id, nombre, ruc, ciudad, sector, telefono, correo_contacto, responsable_laboral,
       direccion, actividad, es_interna
FROM empresa;

-- V02 | Convenios con su empresa
CREATE OR REPLACE VIEW v_convenio WITH (security_invoker = true) AS
SELECT c.id, c.empresa_id, c.fecha_inicio, c.fecha_fin, c.tipo, c.cupos,
       e.nombre AS empresa__nombre, e.ciudad AS empresa__ciudad
FROM convenio c
JOIN empresa e ON e.id = c.empresa_id;

-- V03 | Tutores laborales con su empresa, sin la contraseña cifrada
CREATE OR REPLACE VIEW v_tutor_laboral WITH (security_invoker = true) AS
SELECT u.id, u.cedula, u.nombres, u.apellidos, u.correo, u.rol, u.activo,
       t.empresa_id, e.nombre AS empresa_nombre
FROM usuario u
LEFT JOIN tutor_empresa t ON t.usuario_id = u.id
LEFT JOIN empresa e       ON e.id = t.empresa_id
WHERE u.rol = 'tutor_laboral';

-- V04 | Todas las versiones de los documentos con el estudiante y quien las revisó, sin el PDF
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

-- V05 | Estudiantes incluidos en cada memo
CREATE OR REPLACE VIEW v_memo_estudiantes WITH (security_invoker = true) AS
SELECT m.id AS memo_id,
       (SELECT count(*) FROM practica p WHERE p.memo_inicio_id = m.id)::INTEGER AS n_inicio,
       (SELECT count(*) FROM practica p WHERE p.memo_fin_id = m.id)::INTEGER    AS n_fin
FROM memo m;

-- ---------------------------------------------------------------------
-- FUNCIONES
-- ---------------------------------------------------------------------

-- F01 | Convenios a mostrar y sus cupos ocupados en el período. En un período de solo lectura,
--       solo los que regían en sus fechas.
CREATE OR REPLACE FUNCTION fn_convenios_periodo(p_periodo_id INTEGER, p_solo_lectura BOOLEAN)
RETURNS TABLE (convenio_id INTEGER, usados INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT c.id, coalesce(u.usados, 0)
    FROM convenio c
    LEFT JOIN (SELECT p.convenio_id, count(*)::INTEGER AS usados
               FROM practica p
               WHERE p.periodo_id = p_periodo_id AND p.convenio_id IS NOT NULL AND p.estado <> 'retirado'
               GROUP BY p.convenio_id) u ON u.convenio_id = c.id
    WHERE NOT p_solo_lectura
       OR EXISTS (SELECT 1 FROM periodo pe
                  WHERE pe.id = p_periodo_id
                    AND c.fecha_inicio <= pe.fecha_fin AND c.fecha_fin >= pe.fecha_inicio);
$$;

-- F02 | Empresas a mostrar, con el convenio que termina más tarde. En un período de solo lectura,
--       solo las que tenían convenio o estudiantes.
CREATE OR REPLACE FUNCTION fn_empresas_periodo(p_periodo_id INTEGER, p_solo_lectura BOOLEAN)
RETURNS TABLE (empresa_id INTEGER, convenio_inicio DATE, convenio_fin DATE)
LANGUAGE sql STABLE AS $$
    SELECT e.id, u.fecha_inicio, u.fecha_fin
    FROM empresa e
    LEFT JOIN (SELECT DISTINCT ON (c.empresa_id) c.empresa_id, c.fecha_inicio, c.fecha_fin
               FROM fn_convenios_periodo(p_periodo_id, p_solo_lectura) f
               JOIN convenio c ON c.id = f.convenio_id
               ORDER BY c.empresa_id, c.fecha_fin DESC, c.id DESC) u ON u.empresa_id = e.id
    WHERE NOT p_solo_lectura
       OR u.empresa_id IS NOT NULL
       OR EXISTS (SELECT 1 FROM practica p WHERE p.empresa_id = e.id AND p.periodo_id = p_periodo_id);
$$;

-- F03 | Lugares que la tutora puede asignar: departamentos internos y empresas con un convenio que
--       no haya terminado (incluye los que aún no empiezan). libres es NULL si no hay límite.
CREATE OR REPLACE FUNCTION fn_lugares_asignables(p_periodo_id INTEGER, p_hoy DATE)
RETURNS TABLE (id INTEGER, nombre TEXT, ciudad TEXT, es_interna BOOLEAN, libres INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT e.id, e.nombre::TEXT, e.ciudad::TEXT, e.es_interna, CASE WHEN NOT e.es_interna THEN v.libres END
    FROM empresa e
    LEFT JOIN (SELECT c.empresa_id,
                      CASE WHEN bool_and(coalesce(c.cupos, 0) > 0)
                           THEN sum(greatest(0, c.cupos - f.usados))::INTEGER END AS libres
               FROM convenio c
               JOIN fn_convenios_periodo(p_periodo_id, FALSE) f ON f.convenio_id = c.id
               WHERE c.fecha_fin >= p_hoy
               GROUP BY c.empresa_id) v ON v.empresa_id = e.id
    WHERE e.es_interna OR v.empresa_id IS NOT NULL;
$$;

-- F04 | Practicantes de cada tutor laboral en el período
CREATE OR REPLACE FUNCTION fn_practicantes_tutor(p_periodo_id INTEGER)
RETURNS TABLE (tutor_id INTEGER, total INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT p.tutor_laboral_id, count(*)::INTEGER
    FROM practica p
    WHERE p.periodo_id = p_periodo_id AND p.tutor_laboral_id IS NOT NULL AND p.estado <> 'retirado'
    GROUP BY p.tutor_laboral_id;
$$;

-- F05 | Indica si el tutor tiene practicantes sin terminar, sin contar los de p_excepto_empresa
CREATE OR REPLACE FUNCTION fn_tutor_a_cargo(p_tutor_id INTEGER, p_excepto_empresa INTEGER DEFAULT NULL)
RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM practica p
        WHERE p.tutor_laboral_id = p_tutor_id
          AND p.estado IN ('asignado', 'docs_inicio', 'memo_inicio', 'en_practica', 'cierre')
          AND (p_excepto_empresa IS NULL OR p.empresa_id IS DISTINCT FROM p_excepto_empresa));
$$;

-- F06 | Indica si ya hay un usuario con esa cédula o ese correo (NULL no se compara)
CREATE OR REPLACE FUNCTION fn_usuario_registrado(p_cedula TEXT, p_correo TEXT, p_excluir INTEGER DEFAULT NULL)
RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM usuario u
        WHERE (u.cedula = p_cedula::BPCHAR OR lower(u.correo) = lower(p_correo))
          AND u.id IS DISTINCT FROM p_excluir);
$$;

-- F07 | Seguimiento: fn_practicas_en_curso con las horas que ya debieron cumplirse según la
--       planificación y los datos de la última visita
CREATE OR REPLACE FUNCTION fn_seguimiento(p_usuario_id INTEGER, p_periodo_id INTEGER, p_hoy DATE)
RETURNS TABLE (practica_id INTEGER, horas INTEGER, informes INTEGER, entregados INTEGER, atrasados INTEGER[],
               sin_visita BOOLEAN, visita_fecha DATE, visita_cumple BOOLEAN, visita_observaciones TEXT)
LANGUAGE sql STABLE AS $$
    SELECT p.id,
           CASE WHEN p.estado IN ('cierre', 'memo_fin', 'finalizado') THEN p.horas_totales::INTEGER
                ELSE p.horas_reconocidas + coalesce(h.total, 0) END,
           c.informes, c.entregados, c.atrasados, c.sin_visita, v.fecha, v.cumple, v.observaciones
    FROM fn_practicas_en_curso(p_usuario_id, p_periodo_id, p_hoy) c
    JOIN practica p ON p.id = c.practica_id
    LEFT JOIN LATERAL (SELECT sum(a.horas)::INTEGER AS total
                       FROM actividad_plan a
                       WHERE a.practica_id = p.id AND a.fecha <= p_hoy
                         AND (p.reanudacion IS NULL OR a.fecha >= p.reanudacion)) h ON TRUE
    LEFT JOIN LATERAL (SELECT x.fecha, x.cumple, x.observaciones
                       FROM visita x
                       WHERE x.practica_id = p.id
                       ORDER BY x.fecha DESC, x.id DESC
                       LIMIT 1) v ON TRUE;
$$;

-- ---------------------------------------------------------------------
-- PROCEDIMIENTOS
-- ---------------------------------------------------------------------

-- P01 | Crea una empresa o departamento (p_id NULL) o actualiza el existente
CREATE OR REPLACE PROCEDURE sp_guardar_empresa(
    INOUT p_id INTEGER, p_nombre TEXT, p_ruc TEXT, p_es_interna BOOLEAN, p_ciudad TEXT, p_sector TEXT,
    p_direccion TEXT, p_actividad TEXT, p_responsable TEXT, p_telefono TEXT, p_correo TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_id IS NULL THEN
        INSERT INTO empresa (nombre, ruc, es_interna, ciudad, sector, direccion, actividad,
                             responsable_laboral, telefono, correo_contacto)
        VALUES (p_nombre, p_ruc, p_es_interna, p_ciudad, p_sector, p_direccion, p_actividad,
                p_responsable, p_telefono, p_correo)
        RETURNING id INTO p_id;
        RETURN;
    END IF;
    UPDATE empresa
       SET nombre = p_nombre, ruc = p_ruc, es_interna = p_es_interna, ciudad = p_ciudad, sector = p_sector,
           direccion = p_direccion, actividad = p_actividad, responsable_laboral = p_responsable,
           telefono = p_telefono, correo_contacto = p_correo
     WHERE id = p_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La empresa seleccionada no existe.';
    END IF;
END;
$$;

-- P02 | Crea un convenio (p_id NULL) o actualiza el existente, que no cambia de empresa
CREATE OR REPLACE PROCEDURE sp_guardar_convenio(
    INOUT p_id INTEGER, p_empresa_id INTEGER, p_inicio DATE, p_fin DATE, p_tipo TEXT, p_cupos INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_id IS NULL THEN
        INSERT INTO convenio (empresa_id, fecha_inicio, fecha_fin, tipo, cupos)
        VALUES (p_empresa_id, p_inicio, p_fin, p_tipo, p_cupos)
        RETURNING id INTO p_id;
        RETURN;
    END IF;
    UPDATE convenio SET fecha_inicio = p_inicio, fecha_fin = p_fin, tipo = p_tipo, cupos = p_cupos
     WHERE id = p_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El convenio seleccionado no existe.';
    END IF;
END;
$$;

-- P03 | Crea la cuenta de un tutor laboral en su empresa. La contraseña llega ya cifrada.
CREATE OR REPLACE PROCEDURE sp_crear_tutor_laboral(
    p_cedula TEXT, p_nombres TEXT, p_apellidos TEXT, p_correo TEXT, p_password_hash TEXT, p_empresa_id INTEGER,
    INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol)
    VALUES (p_cedula, p_nombres, p_apellidos, p_correo, p_password_hash, 'tutor_laboral')
    RETURNING id INTO p_id;
    INSERT INTO tutor_empresa (usuario_id, empresa_id) VALUES (p_id, p_empresa_id);
END;
$$;

-- P04 | Cambia el correo, la empresa y, si se envía, la contraseña de un tutor laboral
CREATE OR REPLACE PROCEDURE sp_actualizar_tutor_laboral(
    p_tutor_id INTEGER, p_correo TEXT, p_password_hash TEXT, p_empresa_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE usuario SET correo = p_correo, password_hash = coalesce(p_password_hash, password_hash)
     WHERE id = p_tutor_id AND rol = 'tutor_laboral';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El tutor seleccionado no existe.';
    END IF;
    INSERT INTO tutor_empresa (usuario_id, empresa_id) VALUES (p_tutor_id, p_empresa_id)
    ON CONFLICT (usuario_id) DO UPDATE SET empresa_id = excluded.empresa_id;
END;
$$;

-- P05 | Activa o desactiva la cuenta de un tutor laboral
CREATE OR REPLACE PROCEDURE sp_cambiar_estado_tutor(p_tutor_id INTEGER, INOUT p_activo BOOLEAN)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE usuario SET activo = p_activo WHERE id = p_tutor_id AND rol = 'tutor_laboral';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El tutor seleccionado no existe.';
    END IF;
END;
$$;

-- P06 | Asigna el lugar de prácticas: ocupa un cupo del convenio vigente, reparte las horas desde la
--       fecha de inicio (conserva las actividades ya escritas) y, si cambiaron los datos, devuelve
--       los anexos entregados. Un departamento interno no necesita convenio.
CREATE OR REPLACE PROCEDURE sp_asignar_practica(
    p_practica_id INTEGER, p_empresa_id INTEGER, p_tutor_id INTEGER, p_asignado_por INTEGER, p_inicio DATE,
    p_horas_diarias INTEGER, p_dias TEXT, p_entrada TIME,
    INOUT p_fecha_fin DATE DEFAULT NULL, INOUT p_convenio_fin DATE DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica    practica%ROWTYPE;
    v_empresa     empresa%ROWTYPE;
    v_convenio    convenio%ROWTYPE;
    v_convenio_id INTEGER;
    v_hay         BOOLEAN := FALSE;
    v_actividades TEXT[];
BEGIN
    SELECT * INTO v_practica FROM practica WHERE id = p_practica_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El expediente no existe.';
    END IF;
    SELECT * INTO v_empresa FROM empresa WHERE id = p_empresa_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Selecciona el lugar de prácticas.';
    END IF;

    IF NOT v_empresa.es_interna THEN
        -- El convenio queda bloqueado para que dos asignaciones a la vez no ocupen el mismo cupo.
        FOR v_convenio IN
            SELECT * FROM convenio
            WHERE empresa_id = p_empresa_id AND p_inicio BETWEEN fecha_inicio AND fecha_fin
            ORDER BY fecha_fin DESC, id DESC
            FOR UPDATE
        LOOP
            v_hay := TRUE;
            IF coalesce(v_convenio.cupos, 0) = 0
               OR fn_cupos_usados(v_convenio.id, v_practica.periodo_id, p_practica_id) < v_convenio.cupos THEN
                v_convenio_id := v_convenio.id;
                p_convenio_fin := v_convenio.fecha_fin;
                EXIT;
            END IF;
        END LOOP;
        IF NOT v_hay THEN
            RAISE EXCEPTION '% no tiene un convenio vigente en la fecha de inicio. Regístralo o renuévalo primero.', v_empresa.nombre;
        ELSIF v_convenio_id IS NULL THEN
            RAISE EXCEPTION 'El convenio de % ya tiene todos sus cupos ocupados en este período.', v_empresa.nombre;
        END IF;
    END IF;

    SELECT coalesce(array_agg(a.actividad ORDER BY a.fecha), '{}') INTO v_actividades
    FROM actividad_plan a WHERE a.practica_id = p_practica_id;

    UPDATE practica
       SET empresa_id = p_empresa_id, convenio_id = v_convenio_id, tutor_laboral_id = p_tutor_id,
           asignado_por = p_asignado_por, asignado_en = now(), fecha_inicio = p_inicio, fecha_fin = NULL,
           horas_diarias = p_horas_diarias, dias_laborales = p_dias, hora_entrada = p_entrada,
           estado = 'asignado', memo_inicio_id = NULL, horas_reconocidas = 0, reanudacion = NULL
     WHERE id = p_practica_id;

    DELETE FROM actividad_plan WHERE practica_id = p_practica_id;
    CALL sp_generar_plan(p_practica_id, p_inicio, v_practica.horas_totales::INTEGER, v_actividades, p_fecha_fin);
    IF (SELECT min(a.fecha) FROM actividad_plan a WHERE a.practica_id = p_practica_id) <> p_inicio THEN
        RAISE EXCEPTION 'La fecha de inicio cae en un feriado o en un día que no se trabaja.';
    END IF;

    -- Los anexos ya entregados tienen los datos anteriores.
    IF (v_practica.empresa_id, v_practica.tutor_laboral_id, v_practica.fecha_inicio, v_practica.horas_diarias,
        v_practica.dias_laborales, v_practica.hora_entrada)
       IS DISTINCT FROM (p_empresa_id, p_tutor_id, p_inicio, p_horas_diarias::SMALLINT, p_dias::VARCHAR, p_entrada) THEN
        UPDATE documento
           SET estado = 'rechazado',
               observacion = 'Cambiaron los datos de tu asignación: vuelve a generar y firmar el documento.'
         WHERE practica_id = p_practica_id AND estado <> 'rechazado';
    END IF;
END;
$$;

-- P07 | Cambia el tutor laboral de un expediente
CREATE OR REPLACE PROCEDURE sp_cambiar_tutor_practica(p_practica_id INTEGER, p_tutor_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE practica SET tutor_laboral_id = p_tutor_id WHERE id = p_practica_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El expediente no existe.';
    END IF;
END;
$$;

-- P08 | Reactiva un expediente retirado. Si ya tenía resolución de inicio continúa en prácticas,
--       siempre que su cupo siga libre; si no, vuelve a elegir lugar desde el principio.
CREATE OR REPLACE PROCEDURE sp_reactivar_practica(p_practica_id INTEGER, INOUT p_estado TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica practica%ROWTYPE;
    v_empresa  empresa%ROWTYPE;
    v_cupos    INTEGER;
BEGIN
    SELECT * INTO v_practica FROM practica WHERE id = p_practica_id AND estado = 'retirado' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El expediente no está retirado.';
    END IF;

    IF EXISTS (SELECT 1 FROM resolucion r WHERE r.practica_id = p_practica_id AND r.tipo = 'inicio') THEN
        SELECT * INTO v_empresa FROM empresa WHERE id = v_practica.empresa_id;
        IF NOT v_empresa.es_interna THEN
            SELECT c.cupos INTO v_cupos FROM convenio c WHERE c.id = v_practica.convenio_id FOR UPDATE;
            IF v_cupos > 0
               AND fn_cupos_usados(v_practica.convenio_id, v_practica.periodo_id, p_practica_id) >= v_cupos THEN
                RAISE EXCEPTION 'Su cupo en % ya fue ocupado por otro estudiante.', v_empresa.nombre;
            END IF;
        END IF;
        p_estado := 'en_practica';
        UPDATE practica SET estado = p_estado, motivo_retiro = NULL WHERE id = p_practica_id;
    ELSE
        p_estado := 'habilitado';
        UPDATE practica
           SET estado = p_estado, motivo_retiro = NULL, modalidad = 'empresa', preferencia = NULL,
               pref_empresa_id = NULL, pref_detalle = NULL, empresa_id = NULL, convenio_id = NULL,
               tutor_laboral_id = NULL, memo_inicio_id = NULL, memo_fin_id = NULL,
               fecha_inicio = NULL, fecha_fin = NULL
         WHERE id = p_practica_id;
        DELETE FROM actividad_plan WHERE practica_id = p_practica_id;
        UPDATE documento SET estado = 'rechazado', observacion = 'El expediente se reactivó.'
         WHERE practica_id = p_practica_id AND estado <> 'rechazado';
    END IF;
END;
$$;

-- P09 | Aprueba un documento
CREATE OR REPLACE PROCEDURE sp_aprobar_documento(p_documento_id INTEGER, p_usuario_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE documento
       SET estado = 'aprobado', observacion = NULL, revisado_por = p_usuario_id, revisado_en = now()
     WHERE id = p_documento_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El documento seleccionado no existe.';
    END IF;
END;
$$;

-- P10 | Emite un memo para varios estudiantes, que pasan a esperar su resolución
CREATE OR REPLACE PROCEDURE sp_crear_memo(
    p_periodo_id INTEGER, p_tipo TEXT, p_numero TEXT, p_fecha DATE, p_usuario_id INTEGER, p_practicas INTEGER[],
    INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO memo (periodo_id, tipo, numero, fecha, emitido_por)
    VALUES (p_periodo_id, p_tipo, p_numero, p_fecha, p_usuario_id)
    RETURNING id INTO p_id;
    IF p_tipo = 'inicio' THEN
        UPDATE practica SET memo_inicio_id = p_id, estado = 'memo_inicio' WHERE id = ANY (p_practicas);
    ELSE
        UPDATE practica SET memo_fin_id = p_id, estado = 'memo_fin' WHERE id = ANY (p_practicas);
    END IF;
END;
$$;

-- P11 | Registra una visita de seguimiento
CREATE OR REPLACE PROCEDURE sp_registrar_visita(
    p_practica_id INTEGER, p_fecha DATE, p_cumple BOOLEAN, p_observaciones TEXT, p_usuario_id INTEGER,
    INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO visita (practica_id, fecha, cumple, observaciones, registrada_por)
    VALUES (p_practica_id, p_fecha, p_cumple, p_observaciones, p_usuario_id)
    RETURNING id INTO p_id;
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
        EXECUTE format('REVOKE ALL ON v_empresa, v_convenio, v_tutor_laboral, v_documento_revision, '
                       'v_memo_estudiantes FROM %s', v_rol);
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_convenios_periodo', 'fn_empresas_periodo', 'fn_lugares_asignables',
                                'fn_practicantes_tutor', 'fn_tutor_a_cargo', 'fn_usuario_registrado', 'fn_seguimiento',
                                'sp_guardar_empresa', 'sp_guardar_convenio', 'sp_crear_tutor_laboral',
                                'sp_actualizar_tutor_laboral', 'sp_cambiar_estado_tutor', 'sp_asignar_practica',
                                'sp_cambiar_tutor_practica', 'sp_reactivar_practica', 'sp_aprobar_documento',
                                'sp_crear_memo', 'sp_registrar_visita')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
