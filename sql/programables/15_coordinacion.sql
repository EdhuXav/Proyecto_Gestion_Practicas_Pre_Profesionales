-- =====================================================================
-- 15_coordinacion.sql
-- Módulos del coordinador de carrera (core/views_coordinacion.py):
-- habilitados, resoluciones, formatos, feriados, solicitudes y notificaciones.
-- 4 vistas, 4 funciones y 9 procedimientos.
-- Requiere 01_funciones.sql (fn_validar_cedula), 02_disparadores.sql
-- (trg_solicitud_resolver) y los archivos 10 a 14.
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- VISTAS (security_invoker: respetan el RLS de las tablas).
-- Las columnas relacion__campo permiten cargar la fila en los modelos (core/bd.py).
-- ---------------------------------------------------------------------

-- V01 | Solicitudes de corrección con el estudiante y quien las resolvió.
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

-- V02 | Notificaciones con su destinatario
CREATE OR REPLACE VIEW v_notificacion WITH (security_invoker = true) AS
SELECT n.id, n.usuario_id, n.correo, n.evento, n.asunto, n.cuerpo, n.estado, n.error, n.reintentos,
       n.periodo_id, n.creada_en, u.nombres AS usuario__nombres, u.apellidos AS usuario__apellidos
FROM notificacion n
JOIN usuario u ON u.id = n.usuario_id;

-- V03 | Formatos oficiales con quien los subió, sin el archivo
CREATE OR REPLACE VIEW v_formato_cargado WITH (security_invoker = true) AS
SELECT f.tipo, f.nombre_archivo, f.actualizado_en, f.actualizado_por,
       u.nombres AS actualizado_por__nombres, u.apellidos AS actualizado_por__apellidos
FROM formato f
JOIN usuario u ON u.id = f.actualizado_por;

-- V04 | Feriados
CREATE OR REPLACE VIEW v_feriado WITH (security_invoker = true) AS
SELECT fecha, nombre
FROM feriado;

-- ---------------------------------------------------------------------
-- FUNCIONES
-- ---------------------------------------------------------------------

-- F01 | Comprueba las cédulas de un listado: si son válidas, si ya están en el período y si ya
--       cumplieron sus prácticas en cualquiera
CREATE OR REPLACE FUNCTION fn_verificar_cedulas(p_periodo_id INTEGER, p_cedulas TEXT[])
RETURNS TABLE (cedula TEXT, valida BOOLEAN, en_listado BOOLEAN, cumplida BOOLEAN)
LANGUAGE sql STABLE AS $$
    SELECT c.cedula, fn_validar_cedula(c.cedula),
           EXISTS (SELECT 1 FROM practica p WHERE p.cedula = c.cedula::BPCHAR AND p.periodo_id = p_periodo_id),
           EXISTS (SELECT 1 FROM practica p WHERE p.cedula = c.cedula::BPCHAR AND p.estado = 'finalizado')
    FROM (SELECT DISTINCT unnest(p_cedulas) AS cedula) c;
$$;

-- F02 | Quienes reciben el listado: los tutores académicos o, si no hay, los coordinadores de área
CREATE OR REPLACE FUNCTION fn_destinatarios_listado()
RETURNS TABLE (id INTEGER, nombres TEXT, correo TEXT)
LANGUAGE sql STABLE AS $$
    SELECT u.id, u.nombres::TEXT, u.correo::TEXT
    FROM usuario u
    WHERE u.activo
      AND u.rol = CASE WHEN EXISTS (SELECT 1 FROM usuario t WHERE t.rol = 'tutor_academico' AND t.activo)
                       THEN 'tutor_academico' ELSE 'coord_area' END;
$$;

-- F03 | Solicitudes del período. Las pendientes se ven en todo período editable. Sin período, o si
--       el período no tiene límites de fecha, se muestran todas.
CREATE OR REPLACE FUNCTION fn_solicitudes_periodo(p_periodo_id INTEGER, p_solo_lectura BOOLEAN)
RETURNS TABLE (id INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT s.id
    FROM solicitud_correccion s
    LEFT JOIN fn_rango_periodo(p_periodo_id) r ON TRUE
    WHERE ((r.desde IS NULL OR s.creada_en >= r.desde) AND (r.hasta IS NULL OR s.creada_en < r.hasta))
       OR (NOT p_solo_lectura AND s.estado = 'pendiente');
$$;

-- F04 | Notificaciones del período; las que no guardan período se ubican por su fecha
CREATE OR REPLACE FUNCTION fn_notificaciones_periodo(p_periodo_id INTEGER)
RETURNS TABLE (id INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT n.id
    FROM notificacion n
    LEFT JOIN fn_rango_periodo(p_periodo_id) r ON TRUE
    WHERE p_periodo_id IS NULL
       OR n.periodo_id = p_periodo_id
       OR (n.periodo_id IS NULL
           AND (r.desde IS NULL OR n.creada_en >= r.desde) AND (r.hasta IS NULL OR n.creada_en < r.hasta));
$$;

-- ---------------------------------------------------------------------
-- PROCEDIMIENTOS
-- ---------------------------------------------------------------------

-- P01 | Crea los expedientes del listado, en su orden, y los enlaza a la cuenta del estudiante.
--       p_estudiantes: [{"cedula", "apellidos", "nombres", "correo", "semestre", "condicion"}]
CREATE OR REPLACE PROCEDURE sp_habilitar_practicas(
    p_periodo_id INTEGER, p_carrera_id INTEGER, p_creado_por INTEGER, p_horas_totales INTEGER, p_estudiantes JSONB,
    INOUT p_ids INTEGER[] DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    WITH nuevos AS (
        INSERT INTO practica (periodo_id, carrera_id, cedula, apellidos, nombres, correo, semestre, condicion,
                              estudiante_id, horas_totales, creado_por)
        SELECT p_periodo_id, p_carrera_id, e.dato->>'cedula', e.dato->>'apellidos', e.dato->>'nombres',
               e.dato->>'correo', (e.dato->>'semestre')::SMALLINT, e.dato->>'condicion',
               (SELECT u.id FROM usuario u WHERE u.cedula = (e.dato->>'cedula')::BPCHAR AND u.rol = 'estudiante'),
               p_horas_totales, p_creado_por
        FROM jsonb_array_elements(p_estudiantes) WITH ORDINALITY AS e (dato, n)
        ORDER BY e.n
        RETURNING id)
    SELECT array_agg(id ORDER BY id) INTO p_ids FROM nuevos;
END;
$$;

-- P02 | Quita del listado un expediente sin documentos ni resoluciones
CREATE OR REPLACE PROCEDURE sp_quitar_practica(p_practica_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM documento d WHERE d.practica_id = p_practica_id)
       OR EXISTS (SELECT 1 FROM resolucion r WHERE r.practica_id = p_practica_id) THEN
        RAISE EXCEPTION 'Este expediente ya tiene documentos: usa la opción de retirar.';
    END IF;
    DELETE FROM practica WHERE id = p_practica_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El expediente no existe.';
    END IF;
END;
$$;

-- P03 | Marca los expedientes como enviados a la tutora de prácticas
CREATE OR REPLACE PROCEDURE sp_enviar_listado(p_practicas INTEGER[])
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE practica SET enviado_en = now() WHERE id = ANY (p_practicas);
END;
$$;

-- P04 | Emite la resolución que espera el expediente y lo avanza: con el memo de inicio queda en
--       prácticas; con el de fin o la ayudantía, finalizado
CREATE OR REPLACE PROCEDURE sp_emitir_resolucion(
    p_practica_id INTEGER, p_numero TEXT, p_fecha DATE, p_usuario_id INTEGER,
    INOUT p_id INTEGER DEFAULT NULL, INOUT p_tipo TEXT DEFAULT NULL, INOUT p_estado TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    SELECT CASE p.estado WHEN 'memo_inicio' THEN 'inicio' ELSE 'fin' END INTO p_tipo
    FROM practica p WHERE p.id = p_practica_id AND p.estado IN ('memo_inicio', 'memo_fin') FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La acción no corresponde al estado actual del expediente.';
    END IF;
    INSERT INTO resolucion (practica_id, tipo, numero, fecha, emitida_por)
    VALUES (p_practica_id, p_tipo, p_numero, p_fecha, p_usuario_id)
    RETURNING id INTO p_id;
    p_estado := CASE p_tipo WHEN 'inicio' THEN 'en_practica' ELSE 'finalizado' END;
    UPDATE practica SET estado = p_estado WHERE id = p_practica_id;
END;
$$;

-- P05 | Sube un formato oficial o reemplaza el anterior
CREATE OR REPLACE PROCEDURE sp_guardar_formato(p_tipo TEXT, p_nombre TEXT, p_contenido BYTEA, p_usuario_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO formato (tipo, nombre_archivo, contenido, actualizado_por, actualizado_en)
    VALUES (p_tipo, p_nombre, p_contenido, p_usuario_id, now())
    ON CONFLICT (tipo) DO UPDATE
       SET nombre_archivo = excluded.nombre_archivo, contenido = excluded.contenido,
           actualizado_por = excluded.actualizado_por, actualizado_en = excluded.actualizado_en;
END;
$$;

-- P06 | Quita un formato oficial
CREATE OR REPLACE PROCEDURE sp_quitar_formato(p_tipo TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    DELETE FROM formato WHERE tipo = p_tipo;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ese formato no está cargado.';
    END IF;
END;
$$;

-- P07 | Guarda un feriado y cuenta las planificaciones sin entregar que tienen ese día
CREATE OR REPLACE PROCEDURE sp_guardar_feriado(p_fecha DATE, p_nombre TEXT, INOUT p_afectados INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO feriado (fecha, nombre) VALUES (p_fecha, p_nombre)
    ON CONFLICT (fecha) DO UPDATE SET nombre = excluded.nombre;
    SELECT count(*) INTO p_afectados
    FROM actividad_plan a
    JOIN practica p ON p.id = a.practica_id
    WHERE a.fecha = p_fecha AND p.estado = 'asignado';
END;
$$;

-- P08 | Quita un feriado
CREATE OR REPLACE PROCEDURE sp_quitar_feriado(p_fecha DATE)
LANGUAGE plpgsql AS $$
BEGIN
    DELETE FROM feriado WHERE fecha = p_fecha;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El feriado seleccionado no existe.';
    END IF;
END;
$$;

-- P09 | Aprueba o rechaza una solicitud de corrección. trg_solicitud_resolver comprueba que siga
--       pendiente y, al aprobarla, cambia el dato del estudiante.
CREATE OR REPLACE PROCEDURE sp_resolver_solicitud(
    p_solicitud_id INTEGER, p_estado TEXT, p_usuario_id INTEGER, p_motivo TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE solicitud_correccion
       SET estado = p_estado, resuelta_por = p_usuario_id, motivo_rechazo = p_motivo
     WHERE id = p_solicitud_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La solicitud seleccionada no existe.';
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
        EXECUTE format('REVOKE ALL ON v_solicitud_correccion, v_notificacion, v_formato_cargado, v_feriado FROM %s', v_rol);
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_verificar_cedulas', 'fn_destinatarios_listado', 'fn_solicitudes_periodo',
                                'fn_notificaciones_periodo', 'sp_habilitar_practicas', 'sp_quitar_practica',
                                'sp_enviar_listado', 'sp_emitir_resolucion', 'sp_guardar_formato', 'sp_quitar_formato',
                                'sp_guardar_feriado', 'sp_quitar_feriado', 'sp_resolver_solicitud')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
