-- =====================================================================
-- 13_comunes.sql
-- Páginas compartidas por los roles (core/views_comunes.py): inicio,
-- expediente, matriz, imprevistos y descargas.
-- 7 vistas, 6 funciones y 4 procedimientos.
-- Requiere 10_estudiante.sql, 11_sesion_periodo.sql y 12_flujo.sql.
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- VISTAS (security_invoker: respetan el RLS de las tablas).
-- Las columnas relacion__campo permiten cargar la fila en los modelos (core/bd.py).
-- ---------------------------------------------------------------------

-- V01 | Carreras
CREATE OR REPLACE VIEW v_carrera WITH (security_invoker = true) AS
SELECT id, nombre
FROM carrera;

-- V02 | Coordinadores que reciben los avisos
CREATE OR REPLACE VIEW v_coordinador_activo WITH (security_invoker = true) AS
SELECT id, nombres, apellidos, correo
FROM usuario
WHERE rol = 'coordinador' AND activo;

-- V03 | Imprevistos con el estudiante, su lugar y el estado de su expediente
CREATE OR REPLACE VIEW v_imprevisto WITH (security_invoker = true) AS
SELECT i.id, i.practica_id, i.fecha, i.descripcion, i.estado, i.horas_cumplidas, i.nota_laboral,
       i.nota_academica, i.resultado, i.nota_coordinacion, i.creado_en, i.resuelto_en,
       p.apellidos AS practica__apellidos, p.nombres AS practica__nombres, p.estado AS practica__estado,
       p.modalidad AS practica__modalidad, p.empresa_id AS practica__empresa_id,
       e.nombre AS practica__empresa__nombre
FROM imprevisto i
JOIN practica p     ON p.id = i.practica_id
LEFT JOIN empresa e ON e.id = p.empresa_id;

-- V04 | Resoluciones con quien las emitió
CREATE OR REPLACE VIEW v_resolucion WITH (security_invoker = true) AS
SELECT r.id, r.practica_id, r.tipo, r.numero, r.fecha, r.emitida_por,
       u.nombres AS emitida_por__nombres, u.apellidos AS emitida_por__apellidos
FROM resolucion r
JOIN usuario u ON u.id = r.emitida_por;

-- V05 | Visitas de seguimiento con quien las registró
CREATE OR REPLACE VIEW v_visita WITH (security_invoker = true) AS
SELECT v.id, v.practica_id, v.fecha, v.cumple, v.observaciones, v.registrada_por,
       u.nombres AS registrada_por__nombres, u.apellidos AS registrada_por__apellidos
FROM visita v
JOIN usuario u ON u.id = v.registrada_por;

-- V06 | Memos con quien los emitió
CREATE OR REPLACE VIEW v_memo WITH (security_invoker = true) AS
SELECT m.id, m.periodo_id, m.tipo, m.numero, m.fecha, m.emitido_por,
       u.nombres AS emitido_por__nombres, u.apellidos AS emitido_por__apellidos, u.rol AS emitido_por__rol
FROM memo m
JOIN usuario u ON u.id = m.emitido_por;

-- V07 | Expedientes que entran en la matriz (desde que tienen lugar), con las siglas y las resoluciones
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
-- FUNCIONES
-- ---------------------------------------------------------------------

-- F01 | Expedientes visibles para el usuario, contados por estado
CREATE OR REPLACE FUNCTION fn_estados_practicas(p_usuario_id INTEGER, p_periodo_id INTEGER)
RETURNS TABLE (estado TEXT, total INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT p.estado::TEXT, count(*)::INTEGER
    FROM fn_practicas_visibles(p_usuario_id, p_periodo_id) f
    JOIN practica p ON p.id = f.id
    GROUP BY p.estado;
$$;

-- F02 | Rango [desde, hasta) de los registros sin período propio: pertenecen al período que empezó
--       antes de su fecha, hasta que empieza el siguiente. NULL es sin límite: el primero no tiene
--       inicio, y el último y el activo no tienen fin.
CREATE OR REPLACE FUNCTION fn_rango_periodo(p_periodo_id INTEGER)
RETURNS TABLE (desde TIMESTAMPTZ, hasta TIMESTAMPTZ)
LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN o.anterior IS NOT NULL THEN o.fecha_inicio::TIMESTAMP AT TIME ZONE 'America/Guayaquil' END,
           CASE WHEN o.estado <> 'activo' THEN o.siguiente::TIMESTAMP AT TIME ZONE 'America/Guayaquil' END
    FROM (SELECT id, fecha_inicio, estado,
                 lag(fecha_inicio)  OVER (ORDER BY fecha_inicio, id) AS anterior,
                 lead(fecha_inicio) OVER (ORDER BY fecha_inicio, id) AS siguiente
          FROM periodo) o
    WHERE o.id = p_periodo_id;
$$;

-- F03 | Seguimiento de los expedientes con resolución de inicio. Se pide un informe por cada mes
--       (30 días) con días de trabajo; se atrasa el que no se entregó al terminar su mes.
CREATE OR REPLACE FUNCTION fn_practicas_en_curso(p_usuario_id INTEGER, p_periodo_id INTEGER, p_hoy DATE)
RETURNS TABLE (practica_id INTEGER, estado TEXT, informes INTEGER, entregados INTEGER,
               atrasados INTEGER[], ultima_visita DATE, sin_visita BOOLEAN)
LANGUAGE sql STABLE AS $$
    SELECT p.id, p.estado::TEXT, i.total, d.total, i.atrasados, v.ultima,
           p.estado = 'en_practica' AND p.fecha_inicio <= p_hoy AND (v.ultima IS NULL OR v.ultima < p_hoy - 30)
    FROM fn_practicas_visibles(p_usuario_id, p_periodo_id) f
    JOIN practica p ON p.id = f.id
    CROSS JOIN LATERAL (
        SELECT count(DISTINCT x.numero)::INTEGER AS total, coalesce(array_agg(DISTINCT x.numero::INTEGER), '{}') AS numeros
        FROM documento x
        WHERE x.practica_id = p.id AND x.tipo = 'informe_mensual' AND x.estado <> 'rechazado') d
    CROSS JOIN LATERAL (
        SELECT count(*)::INTEGER AS total,
               coalesce(array_agg(n.numero ORDER BY n.numero)
                        FILTER (WHERE p.fecha_inicio + 30 * n.mes + 29 < p_hoy AND n.numero <> ALL (d.numeros)), '{}') AS atrasados
        FROM (SELECT m.mes, (row_number() OVER (ORDER BY m.mes))::INTEGER AS numero
              FROM (SELECT DISTINCT floor((a.fecha - p.fecha_inicio) / 30.0)::INTEGER AS mes
                    FROM actividad_plan a WHERE a.practica_id = p.id) m) n) i
    CROSS JOIN LATERAL (SELECT max(x.fecha) AS ultima FROM visita x WHERE x.practica_id = p.id) v
    WHERE p.modalidad = 'empresa' AND p.estado IN ('en_practica', 'cierre', 'memo_fin', 'finalizado');
$$;

-- F04 | Pendientes de la página de inicio. Solo calcula los que corresponden al rol; el resto queda en NULL.
CREATE OR REPLACE FUNCTION fn_pendientes_inicio(
    p_usuario_id INTEGER, p_periodo_id INTEGER, p_hoy DATE, p_dias_aviso INTEGER)
RETURNS TABLE (sin_enviar INTEGER, imprevistos INTEGER, solicitudes INTEGER, notificaciones INTEGER,
               documentos INTEGER, atrasados INTEGER, sin_visita INTEGER, convenios INTEGER)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_rol          TEXT;
    v_periodo      periodo%ROWTYPE;
    v_solo_lectura BOOLEAN;
    v_desde        TIMESTAMPTZ;
    v_hasta        TIMESTAMPTZ;
BEGIN
    SELECT u.rol INTO v_rol FROM usuario u WHERE u.id = p_usuario_id;
    SELECT * INTO v_periodo FROM periodo pe WHERE pe.id = p_periodo_id;
    -- Un período cerrado, o ya terminado y no activo, solo se consulta.
    v_solo_lectura := coalesce(v_periodo.estado = 'cerrado'
                               OR (v_periodo.estado <> 'activo' AND v_periodo.fecha_fin < p_hoy), FALSE);

    SELECT count(*) INTO imprevistos
    FROM fn_practicas_visibles(p_usuario_id, p_periodo_id) f
    JOIN imprevisto i ON i.practica_id = f.id
    WHERE i.estado = ANY (CASE v_rol WHEN 'coordinador'   THEN ARRAY['elevado']
                                     WHEN 'tutor_laboral' THEN ARRAY['reportado']
                                     ELSE ARRAY['reportado', 'confirmado'] END);

    IF v_rol = 'coordinador' THEN
        SELECT count(*) INTO sin_enviar
        FROM fn_practicas_visibles(p_usuario_id, p_periodo_id) f
        JOIN practica p ON p.id = f.id
        WHERE p.enviado_en IS NULL;

        SELECT r.desde, r.hasta INTO v_desde, v_hasta FROM fn_rango_periodo(p_periodo_id) r;

        -- Las solicitudes pendientes se ven en todo período editable.
        SELECT count(*) INTO solicitudes
        FROM solicitud_correccion s
        WHERE s.estado = 'pendiente'
          AND (NOT v_solo_lectura
               OR ((v_desde IS NULL OR s.creada_en >= v_desde) AND (v_hasta IS NULL OR s.creada_en < v_hasta)));

        SELECT count(*) INTO notificaciones
        FROM notificacion n
        WHERE n.estado = 'fallido'
          AND (p_periodo_id IS NULL
               OR n.periodo_id = p_periodo_id
               OR (n.periodo_id IS NULL
                   AND (v_desde IS NULL OR n.creada_en >= v_desde) AND (v_hasta IS NULL OR n.creada_en < v_hasta)));
    ELSE
        SELECT count(*) INTO documentos FROM fn_documentos_pendientes(p_usuario_id, p_periodo_id);
    END IF;

    IF v_rol IN ('tutor_academico', 'coord_area') THEN
        SELECT count(*) FILTER (WHERE c.estado = 'en_practica' AND cardinality(c.atrasados) > 0),
               count(*) FILTER (WHERE c.sin_visita)
        INTO atrasados, sin_visita
        FROM fn_practicas_en_curso(p_usuario_id, p_periodo_id, p_hoy) c;

        SELECT count(*) INTO convenios
        FROM convenio c
        WHERE c.fecha_inicio <= p_hoy AND c.fecha_fin BETWEEN p_hoy AND p_hoy + p_dias_aviso
          AND (NOT v_solo_lectura OR (c.fecha_inicio <= v_periodo.fecha_fin AND c.fecha_fin >= v_periodo.fecha_inicio));
    END IF;
    RETURN NEXT;
END;
$$;

-- F05 | Archivo de un documento, solo si el usuario puede ver ese expediente
CREATE OR REPLACE FUNCTION fn_documento_descarga(p_usuario_id INTEGER, p_documento_id INTEGER)
RETURNS TABLE (tipo TEXT, numero INTEGER, cedula TEXT, contenido BYTEA)
LANGUAGE sql STABLE AS $$
    SELECT d.tipo::TEXT, d.numero::INTEGER, p.cedula::TEXT, d.contenido
    FROM documento d
    JOIN practica p ON p.id = d.practica_id
    WHERE d.id = p_documento_id
      AND p.id IN (SELECT f.id FROM fn_practicas_visibles(p_usuario_id, NULL, TRUE) f);
$$;

-- F06 | Archivo de un formato oficial
CREATE OR REPLACE FUNCTION fn_formato_archivo(p_tipo TEXT)
RETURNS TABLE (nombre_archivo TEXT, contenido BYTEA)
LANGUAGE sql STABLE AS $$
    SELECT f.nombre_archivo::TEXT, f.contenido FROM formato f WHERE f.tipo = p_tipo;
$$;

-- ---------------------------------------------------------------------
-- PROCEDIMIENTOS
-- ---------------------------------------------------------------------

-- P01 | La coordinación devuelve el expediente a la etapa en que se corrigen los documentos
CREATE OR REPLACE PROCEDURE sp_devolver_practica(p_practica_id INTEGER, INOUT p_estado TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE practica
       SET estado = CASE WHEN estado = 'memo_inicio'    THEN 'asignado'
                         WHEN modalidad = 'ayudantia'   THEN 'ayudantia'
                         ELSE 'en_practica' END
     WHERE id = p_practica_id AND estado IN ('memo_inicio', 'memo_fin')
    RETURNING estado INTO p_estado;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La acción no corresponde al estado actual del expediente.';
    END IF;
END;
$$;

-- P02 | El estudiante reporta un imprevisto
CREATE OR REPLACE PROCEDURE sp_reportar_imprevisto(
    p_practica_id INTEGER, p_fecha DATE, p_descripcion TEXT, INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO imprevisto (practica_id, fecha, descripcion)
    VALUES (p_practica_id, p_fecha, p_descripcion)
    RETURNING id INTO p_id;
END;
$$;

-- P03 | El tutor laboral lo confirma o la tutora lo eleva, con las horas cumplidas y su nota
CREATE OR REPLACE PROCEDURE sp_tramitar_imprevisto(
    p_imprevisto_id INTEGER, p_estado TEXT, p_horas INTEGER, p_nota TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_estado IS NULL OR p_estado NOT IN ('confirmado', 'elevado') THEN
        RAISE EXCEPTION 'Estado de imprevisto no válido.';
    END IF;
    UPDATE imprevisto
       SET estado          = p_estado,
           horas_cumplidas = p_horas,
           nota_laboral    = CASE WHEN p_estado = 'confirmado' THEN p_nota ELSE nota_laboral END,
           nota_academica  = CASE WHEN p_estado = 'elevado' THEN p_nota ELSE nota_academica END
     WHERE id = p_imprevisto_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El imprevisto seleccionado no existe.';
    END IF;
END;
$$;

-- P04 | La coordinación lo resuelve. Si reconoce las horas, planifica las que faltan desde
--       p_reanudacion y devuelve la nueva fecha de fin.
CREATE OR REPLACE PROCEDURE sp_resolver_imprevisto(
    p_imprevisto_id INTEGER, p_resultado TEXT, p_nota TEXT, p_horas INTEGER, p_reanudacion DATE,
    INOUT p_fecha_fin DATE DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_imprevisto imprevisto%ROWTYPE;
    v_totales    INTEGER;
BEGIN
    UPDATE imprevisto
       SET resultado = p_resultado, nota_coordinacion = p_nota, estado = 'resuelto', resuelto_en = now(),
           horas_cumplidas = CASE WHEN p_resultado = 'reconoce' THEN p_horas ELSE horas_cumplidas END
     WHERE id = p_imprevisto_id
    RETURNING * INTO v_imprevisto;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El imprevisto seleccionado no existe.';
    END IF;

    IF p_resultado = 'reconoce' THEN
        UPDATE practica SET horas_reconocidas = p_horas, reanudacion = p_reanudacion
         WHERE id = v_imprevisto.practica_id
        RETURNING horas_totales INTO v_totales;
        DELETE FROM actividad_plan WHERE practica_id = v_imprevisto.practica_id AND fecha >= v_imprevisto.fecha;
        CALL sp_generar_plan(v_imprevisto.practica_id, p_reanudacion, v_totales - p_horas, '{}'::TEXT[], p_fecha_fin);
    ELSE
        SELECT fecha_fin INTO p_fecha_fin FROM practica WHERE id = v_imprevisto.practica_id;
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
        EXECUTE format('REVOKE ALL ON v_carrera, v_coordinador_activo, v_imprevisto, v_resolucion, v_visita, '
                       'v_memo, v_matriz_practica FROM %s', v_rol);
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_estados_practicas', 'fn_rango_periodo', 'fn_practicas_en_curso',
                                'fn_pendientes_inicio', 'fn_documento_descarga', 'fn_formato_archivo',
                                'sp_devolver_practica', 'sp_reportar_imprevisto', 'sp_tramitar_imprevisto',
                                'sp_resolver_imprevisto')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
