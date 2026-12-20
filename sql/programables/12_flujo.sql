-- =====================================================================
-- 12_flujo.sql
-- Reglas del proceso de prácticas compartidas por tutoría, coordinación y
-- páginas comunes (core/flujo.py): 2 vistas, 4 funciones y 4 procedimientos.
-- Requiere 10_estudiante.sql (v_plan_actividad, v_documento_actual,
-- fn_documentos_estudiante...). Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- VISTAS (security_invoker: respetan el RLS de las tablas)
-- ---------------------------------------------------------------------

-- V01 | Expediente con todos los datos relacionados. Las columnas
--       relacion__campo permiten cargar la fila en los modelos (core/bd.py).
CREATE OR REPLACE VIEW v_practica_completa WITH (security_invoker = true) AS
SELECT p.id, p.periodo_id, p.carrera_id, p.cedula, p.apellidos, p.nombres, p.correo, p.semestre, p.condicion,
       p.estudiante_id, p.enviado_en, p.modalidad, p.estado, p.preferencia, p.pref_empresa_id, p.pref_detalle,
       p.empresa_id, p.convenio_id, p.tutor_laboral_id, p.asignado_por, p.asignado_en, p.dias_laborales,
       p.horas_diarias, p.hora_entrada, p.fecha_inicio, p.fecha_fin, p.horas_totales, p.horas_reconocidas,
       p.reanudacion, p.memo_inicio_id, p.memo_fin_id, p.motivo_retiro, p.creado_por, p.creado_en,
       pe.nombre AS periodo__nombre, pe.fecha_inicio AS periodo__fecha_inicio,
       pe.fecha_fin AS periodo__fecha_fin, pe.estado AS periodo__estado,
       ca.nombre AS carrera__nombre,
       em.nombre AS empresa__nombre, em.ruc AS empresa__ruc, em.ciudad AS empresa__ciudad,
       em.sector AS empresa__sector, em.direccion AS empresa__direccion, em.actividad AS empresa__actividad,
       em.es_interna AS empresa__es_interna,
       pr.nombre AS pref_empresa__nombre,
       co.empresa_id AS convenio__empresa_id, co.fecha_inicio AS convenio__fecha_inicio,
       co.fecha_fin AS convenio__fecha_fin, co.tipo AS convenio__tipo, co.cupos AS convenio__cupos,
       es.cedula AS estudiante__cedula, es.nombres AS estudiante__nombres, es.apellidos AS estudiante__apellidos,
       es.correo AS estudiante__correo, es.rol AS estudiante__rol, es.ciudad AS estudiante__ciudad,
       es.sector AS estudiante__sector, es.activo AS estudiante__activo,
       tl.cedula AS tutor_laboral__cedula, tl.nombres AS tutor_laboral__nombres,
       tl.apellidos AS tutor_laboral__apellidos, tl.correo AS tutor_laboral__correo,
       tl.rol AS tutor_laboral__rol, tl.activo AS tutor_laboral__activo,
       ap.cedula AS asignado_por__cedula, ap.nombres AS asignado_por__nombres,
       ap.apellidos AS asignado_por__apellidos, ap.correo AS asignado_por__correo,
       ap.rol AS asignado_por__rol, ap.activo AS asignado_por__activo,
       mi.periodo_id AS memo_inicio__periodo_id, mi.tipo AS memo_inicio__tipo,
       mi.numero AS memo_inicio__numero, mi.fecha AS memo_inicio__fecha,
       mf.periodo_id AS memo_fin__periodo_id, mf.tipo AS memo_fin__tipo,
       mf.numero AS memo_fin__numero, mf.fecha AS memo_fin__fecha
FROM practica p
JOIN periodo pe       ON pe.id = p.periodo_id
JOIN carrera ca       ON ca.id = p.carrera_id
LEFT JOIN empresa em  ON em.id = p.empresa_id
LEFT JOIN empresa pr  ON pr.id = p.pref_empresa_id
LEFT JOIN convenio co ON co.id = p.convenio_id
LEFT JOIN usuario es  ON es.id = p.estudiante_id
LEFT JOIN usuario tl  ON tl.id = p.tutor_laboral_id
LEFT JOIN usuario ap  ON ap.id = p.asignado_por
LEFT JOIN memo mi     ON mi.id = p.memo_inicio_id
LEFT JOIN memo mf     ON mf.id = p.memo_fin_id;

-- V02 | Requisitos de prácticas de cada carrera
CREATE OR REPLACE VIEW v_requisito_carrera WITH (security_invoker = true) AS
SELECT carrera_id, siglas, semestre_minimo, asignatura, horas_totales
FROM requisito_carrera;

-- ---------------------------------------------------------------------
-- FUNCIONES
-- ---------------------------------------------------------------------

-- F01 | Expedientes que puede ver un usuario según su rol
CREATE OR REPLACE FUNCTION fn_practicas_visibles(
    p_usuario_id INTEGER, p_periodo_id INTEGER, p_cualquier_periodo BOOLEAN DEFAULT FALSE)
RETURNS TABLE (id INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT p.id
    FROM practica p
    JOIN usuario u ON u.id = p_usuario_id
    WHERE (p_cualquier_periodo OR p.periodo_id = p_periodo_id)
      AND (u.rol = 'coordinador'
           OR (p.enviado_en IS NOT NULL
               AND CASE u.rol
                       WHEN 'tutor_academico' THEN TRUE
                       WHEN 'coord_area'      THEN TRUE
                       WHEN 'tutor_laboral'   THEN p.tutor_laboral_id = u.id AND p.estado <> 'retirado'
                       WHEN 'estudiante'      THEN p.estudiante_id = u.id
                                                   OR (p.estudiante_id IS NULL AND p.cedula = u.cedula)
                       ELSE FALSE
                   END));
$$;

-- F02 | Bloquea un expediente del período para modificarlo y lo devuelve solo si el usuario puede verlo
CREATE OR REPLACE FUNCTION fn_bloquear_practica(p_usuario_id INTEGER, p_periodo_id INTEGER, p_practica_id INTEGER)
RETURNS SETOF v_practica_completa
LANGUAGE plpgsql AS $$
BEGIN
    -- Se bloquea antes de leerlo, por si otra persona lo está cambiando a la vez.
    PERFORM 1 FROM practica p WHERE p.id = p_practica_id FOR UPDATE;
    RETURN QUERY
        SELECT v.*
        FROM v_practica_completa v
        WHERE v.id = p_practica_id
          AND v.id IN (SELECT f.id FROM fn_practicas_visibles(p_usuario_id, p_periodo_id) f);
END;
$$;

-- F03 | Cupos ocupados de un convenio en un período
CREATE OR REPLACE FUNCTION fn_cupos_usados(p_convenio_id INTEGER, p_periodo_id INTEGER, p_excluir INTEGER DEFAULT NULL)
RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT count(*)::INTEGER
    FROM practica p
    WHERE p.convenio_id = p_convenio_id
      AND p.periodo_id = p_periodo_id
      AND p.estado <> 'retirado'
      AND p.id IS DISTINCT FROM p_excluir;
$$;

-- F04 | Documentos que esperan la revisión del usuario. Los documentos finales
--       los aprueba el tutor laboral; el resto, la tutora de prácticas.
CREATE OR REPLACE FUNCTION fn_documentos_pendientes(p_usuario_id INTEGER, p_periodo_id INTEGER)
RETURNS TABLE (id INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT d.id
    FROM fn_practicas_visibles(p_usuario_id, p_periodo_id) f
    JOIN practica p  ON p.id = f.id
    JOIN documento d ON d.practica_id = p.id
    JOIN usuario u   ON u.id = p_usuario_id
    WHERE d.estado = 'pendiente'
      AND p.estado <> 'retirado'
      AND CASE u.rol
              WHEN 'tutor_academico' THEN d.tipo NOT IN ('documento_tecnico', 'informe_final')
              WHEN 'tutor_laboral'   THEN d.tipo IN ('documento_tecnico', 'informe_final')
              ELSE TRUE
          END;
$$;

-- ---------------------------------------------------------------------
-- PROCEDIMIENTOS
-- ---------------------------------------------------------------------

-- P01 | Crea los días de trabajo que cubren las horas, sin feriados ni días no laborables,
--       desde una fecha. p_actividades se conserva en el mismo orden.
CREATE OR REPLACE PROCEDURE sp_generar_plan(
    p_practica_id INTEGER, p_desde DATE, p_horas INTEGER, p_actividades TEXT[],
    INOUT p_fecha_fin DATE DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica practica%ROWTYPE;
    v_dia      DATE := p_desde;
    v_horas    INTEGER;
    v_n        INTEGER := 0;
BEGIN
    SELECT * INTO v_practica FROM practica WHERE id = p_practica_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El expediente no existe.';
    END IF;
    p_fecha_fin := v_practica.fecha_fin;
    DELETE FROM actividad_plan WHERE practica_id = p_practica_id AND fecha >= p_desde;

    WHILE p_horas > 0 LOOP
        IF v_dia - v_practica.fecha_inicio > 365 THEN
            RAISE EXCEPTION 'Las prácticas deben completarse en un máximo de 12 meses: aumenta las horas diarias o los días.';
        END IF;
        IF strpos(v_practica.dias_laborales, extract(isodow FROM v_dia)::INTEGER::TEXT) > 0
           AND NOT EXISTS (SELECT 1 FROM feriado f WHERE f.fecha = v_dia) THEN
            v_n := v_n + 1;
            v_horas := least(v_practica.horas_diarias, p_horas);
            INSERT INTO actividad_plan (practica_id, fecha, horas, actividad)
            VALUES (p_practica_id, v_dia, v_horas, coalesce(p_actividades[v_n], ''));
            p_horas := p_horas - v_horas;
            p_fecha_fin := v_dia;
        END IF;
        v_dia := v_dia + 1;
    END LOOP;

    UPDATE practica SET fecha_fin = p_fecha_fin WHERE id = p_practica_id;
END;
$$;

-- P02 | Pasa a la siguiente etapa si están aprobados todos los documentos de la actual
--       y no hay imprevistos en trámite. Devuelve el estado en que queda.
CREATE OR REPLACE PROCEDURE sp_avanzar_practica(
    p_practica_id INTEGER, p_hoy DATE, INOUT p_estado TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica practica%ROWTYPE;
    v_etapas   TEXT[];
BEGIN
    SELECT * INTO v_practica FROM practica WHERE id = p_practica_id FOR UPDATE;
    p_estado := v_practica.estado;
    v_etapas := CASE p_estado
                    WHEN 'asignado'    THEN ARRAY['Inicio']
                    WHEN 'en_practica' THEN ARRAY['Seguimiento', 'Cierre']
                    WHEN 'ayudantia'   THEN ARRAY['Ayudantía']
                END;
    IF v_etapas IS NULL
       OR EXISTS (SELECT 1 FROM imprevisto i WHERE i.practica_id = p_practica_id AND i.estado <> 'resuelto')
       OR EXISTS (SELECT 1 FROM fn_documentos_estudiante(p_practica_id, p_hoy) d
                  WHERE d.etapa = ANY (v_etapas) AND d.doc_estado IS DISTINCT FROM 'aprobado') THEN
        RETURN;
    END IF;

    -- Si el memo ya existe (la coordinación devolvió un documento) no hace falta otro.
    p_estado := CASE p_estado
                    WHEN 'asignado'    THEN CASE WHEN v_practica.memo_inicio_id IS NULL THEN 'docs_inicio' ELSE 'memo_inicio' END
                    WHEN 'en_practica' THEN CASE WHEN v_practica.memo_fin_id IS NULL THEN 'cierre' ELSE 'memo_fin' END
                    ELSE 'memo_fin'
                END;
    UPDATE practica SET estado = p_estado WHERE id = p_practica_id;
END;
$$;

-- P03 | Devuelve un documento al estudiante con observaciones
CREATE OR REPLACE PROCEDURE sp_rechazar_documento(
    p_documento_id INTEGER, p_observacion TEXT, p_usuario_id INTEGER,
    INOUT p_revisado_en TIMESTAMPTZ DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE documento
       SET estado = 'rechazado', observacion = p_observacion, revisado_por = p_usuario_id, revisado_en = now()
     WHERE id = p_documento_id
    RETURNING revisado_en INTO p_revisado_en;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El documento seleccionado no existe.';
    END IF;
END;
$$;

-- P04 | Retira un expediente del listado
CREATE OR REPLACE PROCEDURE sp_retirar_practica(p_practica_id INTEGER, p_motivo TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE practica SET estado = 'retirado', motivo_retiro = p_motivo WHERE id = p_practica_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El expediente no existe.';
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
        EXECUTE format('REVOKE ALL ON v_practica_completa, v_requisito_carrera FROM %s', v_rol);
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('fn_practicas_visibles', 'fn_bloquear_practica', 'fn_cupos_usados',
                                'fn_documentos_pendientes', 'sp_generar_plan', 'sp_avanzar_practica',
                                'sp_rechazar_documento', 'sp_retirar_practica')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
