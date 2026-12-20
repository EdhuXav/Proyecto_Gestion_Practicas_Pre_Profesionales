-- =====================================================================
-- 10_estudiante.sql
-- Portal del estudiante (core/views_estudiante.py): 5 vistas, 6 funciones
-- y 10 procedimientos sobre el modelo vigente (practica, documento...).
-- Requiere sql/08_flujo_practicas_laborales.sql y fn_validar_cedula.
-- Es repetible: no borra tablas ni registros.
--
-- La fecha de hoy llega como parámetro (p_hoy) porque la conexión trabaja
-- en UTC y current_date cambiaría de día a las 19:00 de Ecuador.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- VISTAS (security_invoker: respetan el RLS de las tablas)
-- ---------------------------------------------------------------------

-- V01 | Expediente con los nombres de empresa, preferencia y tutores
CREATE OR REPLACE VIEW v_practica_detalle WITH (security_invoker = true) AS
SELECT p.id, p.periodo_id, p.carrera_id, p.cedula, p.apellidos, p.nombres,
       btrim(p.apellidos || ' ' || p.nombres) AS nombre_completo,
       p.estudiante_id, p.enviado_en, p.modalidad, p.estado,
       CASE p.estado
           WHEN 'habilitado'  THEN 'Debe elegir lugar'
           WHEN 'preferencia' THEN 'Espera asignación de lugar'
           WHEN 'asignado'    THEN 'Entrega de documentos'
           WHEN 'docs_inicio' THEN 'Espera memo de inicio'
           WHEN 'memo_inicio' THEN 'Espera resolución de inicio'
           WHEN 'en_practica' THEN 'En prácticas'
           WHEN 'cierre'      THEN 'Espera memo de fin'
           WHEN 'memo_fin'    THEN 'Espera resolución de fin'
           WHEN 'finalizado'  THEN 'Finalizado'
           WHEN 'ayudantia'   THEN 'Ayudantía en revisión'
           WHEN 'retirado'    THEN 'Retirado'
       END AS estado_nombre,
       p.preferencia, p.pref_empresa_id, pe.nombre AS pref_empresa_nombre, p.pref_detalle,
       p.empresa_id, e.nombre AS empresa_nombre, e.actividad AS empresa_actividad,
       e.direccion AS empresa_direccion, e.sector AS empresa_sector, e.ciudad AS empresa_ciudad,
       p.convenio_id,
       p.tutor_laboral_id, btrim(tl.nombres || ' ' || tl.apellidos) AS tutor_laboral_nombre,
       tl.correo AS tutor_laboral_correo,
       p.asignado_por, btrim(ap.nombres || ' ' || ap.apellidos) AS asignado_por_nombre,
       ap.correo AS asignado_por_correo,
       p.dias_laborales, p.horas_diarias, p.hora_entrada, p.fecha_inicio, p.fecha_fin,
       p.horas_totales, p.horas_reconocidas, p.reanudacion, p.motivo_retiro
FROM practica p
LEFT JOIN empresa pe ON pe.id = p.pref_empresa_id
LEFT JOIN empresa e  ON e.id  = p.empresa_id
LEFT JOIN usuario tl ON tl.id = p.tutor_laboral_id
LEFT JOIN usuario ap ON ap.id = p.asignado_por;

-- V02 | Días de la planificación con el nombre del feriado, si cae en uno
CREATE OR REPLACE VIEW v_plan_actividad WITH (security_invoker = true) AS
SELECT a.id, a.practica_id, a.fecha, a.horas, a.actividad, f.nombre AS feriado
FROM actividad_plan a
LEFT JOIN feriado f ON f.fecha = a.fecha;

-- V03 | Última versión de cada documento, sin el contenido del PDF
CREATE OR REPLACE VIEW v_documento_actual WITH (security_invoker = true) AS
SELECT DISTINCT ON (d.practica_id, d.tipo, d.numero)
       d.id, d.practica_id, d.tipo, d.numero, d.horas, d.nombre_archivo, d.tamano_bytes,
       d.estado, d.observacion, d.subido_en, d.revisado_por, d.revisado_en
FROM documento d
ORDER BY d.practica_id, d.tipo, d.numero, d.id DESC;

-- V04 | Formatos oficiales disponibles, sin el archivo
CREATE OR REPLACE VIEW v_formato WITH (security_invoker = true) AS
SELECT tipo, nombre_archivo, actualizado_por, actualizado_en
FROM formato;

-- V05 | Tutoras de prácticas que reciben los avisos
CREATE OR REPLACE VIEW v_tutor_academico_activo WITH (security_invoker = true) AS
SELECT id, nombres, apellidos, correo
FROM usuario
WHERE rol = 'tutor_academico' AND activo;

-- ---------------------------------------------------------------------
-- FUNCIONES
-- ---------------------------------------------------------------------

-- F01 | Expediente enviado del estudiante en un período, por su cuenta o su cédula
CREATE OR REPLACE FUNCTION fn_practica_estudiante(p_usuario_id INTEGER, p_periodo_id INTEGER)
RETURNS SETOF v_practica_detalle
LANGUAGE sql STABLE AS $$
    SELECT v.*
    FROM v_practica_detalle v
    JOIN usuario u ON u.id = p_usuario_id
    WHERE v.periodo_id = p_periodo_id
      AND v.enviado_en IS NOT NULL
      AND (v.estudiante_id = u.id OR (v.estudiante_id IS NULL AND v.cedula = u.cedula))
    ORDER BY v.id
    LIMIT 1;
$$;

-- F02 | Departamentos internos y empresas con convenio vigente.
--       libres es NULL cuando no hay límite de cupos.
CREATE OR REPLACE FUNCTION fn_lugares_disponibles(p_periodo_id INTEGER, p_hoy DATE)
RETURNS TABLE (id INTEGER, nombre VARCHAR, sector VARCHAR, ciudad VARCHAR, direccion VARCHAR,
               actividad TEXT, es_interna BOOLEAN, libres INTEGER)
LANGUAGE sql STABLE AS $$
    WITH usos AS (
        SELECT p.convenio_id, count(*)::INTEGER AS usados
        FROM practica p
        WHERE p.periodo_id = p_periodo_id AND p.convenio_id IS NOT NULL AND p.estado <> 'retirado'
        GROUP BY p.convenio_id
    ), vigentes AS (
        SELECT c.empresa_id,
               bool_and(c.cupos IS NOT NULL) AS limitado,
               sum(greatest(0, c.cupos - coalesce(u.usados, 0)))::INTEGER AS libres
        FROM convenio c
        LEFT JOIN usos u ON u.convenio_id = c.id
        WHERE p_hoy BETWEEN c.fecha_inicio AND c.fecha_fin
        GROUP BY c.empresa_id
    )
    SELECT e.id, e.nombre, e.sector, e.ciudad, e.direccion, e.actividad, e.es_interna,
           CASE WHEN v.limitado AND NOT e.es_interna THEN v.libres END
    FROM empresa e
    LEFT JOIN vigentes v ON v.empresa_id = e.id
    WHERE e.es_interna OR v.empresa_id IS NOT NULL
    ORDER BY e.nombre, e.id;
$$;

-- F03 | Se edita hasta entregar el Anexo 2 y, tras un imprevisto, desde que retoma
CREATE OR REPLACE FUNCTION fn_plan_editable(p_practica_id INTEGER)
RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$
    SELECT coalesce((
        SELECT CASE p.estado
                   WHEN 'asignado' THEN NOT EXISTS (
                       SELECT 1 FROM documento d
                       WHERE d.practica_id = p.id AND d.tipo = 'anexo2' AND d.estado IN ('pendiente', 'aprobado'))
                   WHEN 'en_practica' THEN p.reanudacion IS NOT NULL
                   ELSE FALSE
               END
        FROM practica p
        WHERE p.id = p_practica_id), FALSE);
$$;

-- F04 | Horas planificadas y problemas que impiden entregar la planificación
CREATE OR REPLACE FUNCTION fn_resumen_plan(p_practica_id INTEGER)
RETURNS TABLE (total INTEGER, problemas TEXT[])
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_practica practica%ROWTYPE;
    v_dias     INTEGER;
    v_vacias   INTEGER;
BEGIN
    SELECT * INTO v_practica FROM practica p WHERE p.id = p_practica_id;
    IF NOT FOUND THEN
        RETURN;
    END IF;

    SELECT count(*), count(*) FILTER (WHERE a.actividad !~ '\S'),
           v_practica.horas_reconocidas
               + coalesce(sum(a.horas) FILTER (WHERE v_practica.reanudacion IS NULL OR a.fecha >= v_practica.reanudacion), 0),
           coalesce(array_agg(format('El %s es feriado (%s). Vuelve a generar los días.',
                                     to_char(a.fecha, 'DD/MM/YYYY'), a.feriado) ORDER BY a.fecha)
                    FILTER (WHERE a.feriado IS NOT NULL
                              AND (v_practica.reanudacion IS NULL OR a.fecha >= v_practica.reanudacion)), '{}')
      INTO v_dias, v_vacias, total, problemas
      FROM v_plan_actividad a
     WHERE a.practica_id = p_practica_id;

    IF v_dias = 0 THEN
        problemas := problemas || 'Aún no has generado los días de trabajo.'::TEXT;
    ELSIF total <> v_practica.horas_totales THEN
        problemas := problemas || format('La planificación suma %s horas y deben ser exactamente %s.',
                                         total, v_practica.horas_totales);
    END IF;
    IF v_vacias > 0 THEN
        problemas := problemas || 'Faltan actividades por describir.'::TEXT;
    END IF;
    RETURN NEXT;
END;
$$;

-- F05 | Documentos que pide el proceso, con su última versión y si hoy se pueden subir
CREATE OR REPLACE FUNCTION fn_documentos_estudiante(p_practica_id INTEGER, p_hoy DATE)
RETURNS TABLE (tipo TEXT, numero INTEGER, nombre TEXT, etapa TEXT, espera TEXT, puede_subir BOOLEAN,
               doc_id INTEGER, doc_estado TEXT, doc_observacion TEXT)
LANGUAGE sql STABLE AS $$
    WITH p AS (
        SELECT * FROM practica WHERE practica.id = p_practica_id
    ), meses AS (   -- un informe por cada mes (30 días) en el que hay días de trabajo
        SELECT row_number() OVER (ORDER BY m.mes)::INTEGER AS n, m.fecha_inicio + 30 * m.mes AS abre
        FROM (SELECT DISTINCT p.fecha_inicio, (a.fecha - p.fecha_inicio) / 30 AS mes
              FROM p JOIN actividad_plan a ON a.practica_id = p.id
              WHERE p.fecha_inicio IS NOT NULL) m
    ), pedidos AS (
        SELECT x.orden, x.tipo, 1 AS numero, x.nombre, 'Inicio' AS etapa,
               'Cuando se asigne tu lugar' AS espera, p.estado = 'asignado' AS abierto
        FROM p CROSS JOIN (VALUES
            (1, 'anexo1',    'Anexo 1: Solicitud de prácticas laborales'),
            (2, 'anexo2',    'Anexo 2: Cuaderno y planificación de actividades'),
            (3, 'anexo3',    'Anexo 3: Carta de entendimiento'),
            (4, 'solicitud', 'Solicitud de autorización')) AS x(orden, tipo, nombre)
        WHERE p.modalidad <> 'ayudantia'
        UNION ALL
        SELECT 5, 'informe_mensual', m.n, 'Informe mensual n.º ' || m.n, 'Seguimiento',
               'Desde el ' || to_char(m.abre, 'DD/MM/YYYY'), p.estado = 'en_practica' AND p_hoy >= m.abre
        FROM p CROSS JOIN meses m
        WHERE p.modalidad <> 'ayudantia'
        UNION ALL
        SELECT 6, 'documento_tecnico', 1, 'Documento técnico', 'Cierre', 'Durante las prácticas',
               p.estado = 'en_practica'
        FROM p WHERE p.modalidad <> 'ayudantia'
        UNION ALL
        SELECT 7, 'informe_final', 1, 'Informe final de prácticas', 'Cierre',
               'Al completar las horas' || coalesce(', el ' || to_char(p.fecha_fin, 'DD/MM/YYYY'), ''),
               p.estado = 'en_practica' AND coalesce(p_hoy >= p.fecha_fin, FALSE)
        FROM p WHERE p.modalidad <> 'ayudantia'
        UNION ALL
        SELECT 1, 'ayudantia', 1, 'Certificación de ayudantía de cátedra', 'Ayudantía', '', p.estado = 'ayudantia'
        FROM p WHERE p.modalidad = 'ayudantia'
    )
    SELECT q.tipo, q.numero, q.nombre, q.etapa, q.espera,
           q.abierto AND d.estado IS DISTINCT FROM 'aprobado',
           d.id, d.estado, d.observacion
    FROM pedidos q
    LEFT JOIN v_documento_actual d
           ON d.practica_id = p_practica_id AND d.tipo = q.tipo AND d.numero = q.numero
    ORDER BY q.orden, q.numero;
$$;

-- F06 | Uso interno de los procedimientos: bloquea el expediente y valida dueño y estado
CREATE OR REPLACE FUNCTION fn_bloquear_practica_estudiante(
    p_usuario_id INTEGER, p_periodo_id INTEGER, p_estados TEXT[] DEFAULT NULL)
RETURNS v_practica_detalle
LANGUAGE plpgsql AS $$
DECLARE
    v_id       INTEGER;
    v_practica v_practica_detalle%ROWTYPE;
BEGIN
    SELECT f.id INTO v_id FROM fn_practica_estudiante(p_usuario_id, p_periodo_id) f;
    -- Se bloquea antes de leer los datos, por si otra persona lo está cambiando a la vez.
    PERFORM 1 FROM practica WHERE id = v_id FOR UPDATE;
    SELECT f.* INTO v_practica FROM fn_practica_estudiante(p_usuario_id, p_periodo_id) f WHERE f.id = v_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No tienes un expediente en este período.';
    END IF;
    IF p_estados IS NOT NULL AND v_practica.estado <> ALL (p_estados) THEN
        RAISE EXCEPTION 'La acción no corresponde al estado actual del expediente (%).', v_practica.estado_nombre;
    END IF;
    RETURN v_practica;
END;
$$;

-- ---------------------------------------------------------------------
-- PROCEDIMIENTOS
-- ---------------------------------------------------------------------

-- P01 | Enlaza el expediente a la cuenta del estudiante por la cédula
CREATE OR REPLACE PROCEDURE sp_vincular_practica_estudiante(p_usuario_id INTEGER, p_periodo_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE practica
       SET estudiante_id = p_usuario_id
     WHERE id = (SELECT f.id FROM fn_practica_estudiante(p_usuario_id, p_periodo_id) f)
       AND estudiante_id IS NULL;
END;
$$;

-- P02 | Pide a la coordinación corregir un dato personal
CREATE OR REPLACE PROCEDURE sp_solicitar_correccion(
    p_usuario_id INTEGER, p_campo TEXT, p_nuevo TEXT, p_justificacion TEXT,
    INOUT p_solicitud_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_usuario  usuario%ROWTYPE;
    v_anterior TEXT;
    v_carrera  INTEGER;
BEGIN
    -- El bloqueo evita dos solicitudes iguales enviadas a la vez.
    SELECT * INTO v_usuario FROM usuario WHERE id = p_usuario_id FOR NO KEY UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El usuario no existe.';
    END IF;
    IF EXISTS (SELECT 1 FROM solicitud_correccion
               WHERE estudiante_id = p_usuario_id AND campo = p_campo AND estado = 'pendiente') THEN
        RAISE EXCEPTION 'Ya tienes una solicitud pendiente para ese dato.';
    END IF;

    CASE p_campo
        WHEN 'cedula' THEN
            IF NOT fn_validar_cedula(p_nuevo) THEN
                RAISE EXCEPTION 'La cédula ingresada no es válida.';
            END IF;
            v_anterior := v_usuario.cedula;
        WHEN 'carrera' THEN
            IF p_nuevo ~ '^[0-9]{1,9}$' THEN
                SELECT id INTO v_carrera FROM carrera WHERE id = p_nuevo::INTEGER;
            END IF;
            IF v_carrera IS NULL THEN
                RAISE EXCEPTION 'La carrera seleccionada no es válida.';
            END IF;
            IF v_carrera = v_usuario.carrera_id THEN
                RAISE EXCEPTION 'Esa ya es tu carrera actual.';
            END IF;
            p_nuevo := v_carrera::TEXT;
            v_anterior := coalesce((SELECT nombre FROM carrera WHERE id = v_usuario.carrera_id), '');
        WHEN 'nombres', 'apellidos' THEN
            v_anterior := CASE p_campo WHEN 'nombres' THEN v_usuario.nombres ELSE v_usuario.apellidos END;
            IF p_nuevo = v_anterior THEN
                RAISE EXCEPTION 'El nuevo valor es igual al actual.';
            END IF;
        ELSE
            RAISE EXCEPTION 'Selecciona el dato que deseas corregir.';
    END CASE;

    INSERT INTO solicitud_correccion (estudiante_id, campo, valor_anterior, valor_nuevo, estado, justificacion)
    VALUES (p_usuario_id, p_campo, v_anterior, p_nuevo, 'pendiente', p_justificacion)
    RETURNING id INTO p_solicitud_id;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'SOLICITAR', 'solicitud_correccion', p_solicitud_id, 'Corrección de ' || p_campo);
END;
$$;

-- P03 | Guarda la preferencia de lugar; devuelve el texto para avisar a la tutora
CREATE OR REPLACE PROCEDURE sp_elegir_preferencia(
    p_usuario_id INTEGER, p_periodo_id INTEGER, p_tipo TEXT, p_empresa_id INTEGER,
    p_empresa_nueva TEXT, p_detalle TEXT, p_hoy DATE,
    INOUT p_mensaje TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica v_practica_detalle%ROWTYPE;
    v_empresa  TEXT;
BEGIN
    CALL sp_vincular_practica_estudiante(p_usuario_id, p_periodo_id);
    v_practica := fn_bloquear_practica_estudiante(p_usuario_id, p_periodo_id, ARRAY['habilitado', 'preferencia']);

    CASE p_tipo
        WHEN 'convenio' THEN
            SELECT l.nombre INTO v_empresa
              FROM fn_lugares_disponibles(p_periodo_id, p_hoy) l WHERE l.id = p_empresa_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Ese lugar ya no está disponible.';
            END IF;
            p_mensaje := 'prefiere ' || v_empresa;
        WHEN 'nueva' THEN
            p_mensaje := format('propone una empresa sin convenio (%s)', p_empresa_nueva);
        WHEN 'tutora' THEN
            p_mensaje := 'pide que tú decidas el lugar';
        ELSE
            RAISE EXCEPTION 'Selecciona una opción.';
    END CASE;
    p_mensaje := v_practica.nombre_completo || ' ' || p_mensaje;

    UPDATE practica
       SET preferencia     = p_tipo,
           pref_empresa_id = CASE WHEN p_tipo = 'convenio' THEN p_empresa_id END,
           pref_detalle    = nullif(p_detalle, ''),
           estado          = 'preferencia'
     WHERE id = v_practica.id;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'ELEGIR', 'practica', v_practica.id, p_mensaje);
END;
$$;

-- P04 | Pide canjear las prácticas por la ayudantía de cátedra
CREATE OR REPLACE PROCEDURE sp_solicitar_ayudantia(
    p_usuario_id INTEGER, p_periodo_id INTEGER, p_horas INTEGER, p_nombre_archivo TEXT, p_contenido BYTEA,
    INOUT p_expediente TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica  v_practica_detalle%ROWTYPE;
    v_documento INTEGER;
BEGIN
    CALL sp_vincular_practica_estudiante(p_usuario_id, p_periodo_id);
    v_practica := fn_bloquear_practica_estudiante(p_usuario_id, p_periodo_id, ARRAY['habilitado', 'preferencia']);
    IF p_horas IS NULL OR p_horas NOT BETWEEN v_practica.horas_totales AND 5000 THEN
        RAISE EXCEPTION 'La ayudantía debe cubrir al menos % horas.', v_practica.horas_totales;
    END IF;

    UPDATE practica
       SET modalidad = 'ayudantia', estado = 'ayudantia',
           preferencia = NULL, pref_empresa_id = NULL, pref_detalle = NULL
     WHERE id = v_practica.id;

    INSERT INTO documento (practica_id, tipo, numero, horas, nombre_archivo, contenido, tamano_bytes)
    VALUES (v_practica.id, 'ayudantia', 1, p_horas, p_nombre_archivo, p_contenido, octet_length(p_contenido))
    RETURNING id INTO v_documento;

    p_expediente := v_practica.nombre_completo;
    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'SUBIR', 'documento', v_documento, 'Ayudantía de cátedra de ' || p_expediente);
END;
$$;

-- P05 | Retira el pedido de ayudantía para volver a elegir un lugar
CREATE OR REPLACE PROCEDURE sp_retirar_ayudantia(p_usuario_id INTEGER, p_periodo_id INTEGER)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica v_practica_detalle%ROWTYPE;
BEGIN
    CALL sp_vincular_practica_estudiante(p_usuario_id, p_periodo_id);
    v_practica := fn_bloquear_practica_estudiante(p_usuario_id, p_periodo_id, ARRAY['ayudantia']);

    UPDATE practica SET modalidad = 'empresa', estado = 'habilitado' WHERE id = v_practica.id;
    UPDATE documento
       SET estado = 'rechazado', observacion = 'El estudiante retiró el pedido.'
     WHERE practica_id = v_practica.id AND tipo = 'ayudantia' AND estado = 'pendiente';

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'ACTUALIZAR', 'practica', v_practica.id,
            v_practica.nombre_completo || ' retiró su pedido de ayudantía');
END;
$$;

-- P06 | El estudiante no realizará las prácticas en el período
CREATE OR REPLACE PROCEDURE sp_rechazar_practica(
    p_usuario_id INTEGER, p_periodo_id INTEGER, p_motivo TEXT,
    INOUT p_expediente TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica v_practica_detalle%ROWTYPE;
BEGIN
    CALL sp_vincular_practica_estudiante(p_usuario_id, p_periodo_id);
    v_practica := fn_bloquear_practica_estudiante(p_usuario_id, p_periodo_id,
        ARRAY['habilitado', 'preferencia', 'asignado', 'docs_inicio', 'memo_inicio', 'ayudantia']);

    UPDATE practica SET estado = 'retirado', motivo_retiro = p_motivo WHERE id = v_practica.id;

    p_expediente := v_practica.nombre_completo;
    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'RETIRAR', 'practica', v_practica.id,
            p_expediente || ' rechazó la práctica: ' || p_motivo);
END;
$$;

-- P07 | Guarda las actividades: {"id del día": "actividad"}
CREATE OR REPLACE PROCEDURE sp_guardar_plan(p_usuario_id INTEGER, p_periodo_id INTEGER, p_actividades JSONB)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica v_practica_detalle%ROWTYPE;
    v_cambios  INTEGER;
BEGIN
    CALL sp_vincular_practica_estudiante(p_usuario_id, p_periodo_id);
    v_practica := fn_bloquear_practica_estudiante(p_usuario_id, p_periodo_id, ARRAY['asignado', 'en_practica']);
    IF NOT fn_plan_editable(v_practica.id) THEN
        RAISE EXCEPTION 'La planificación ya fue entregada. Si debes cambiarla, pide a la tutora que te devuelva el Anexo 2.';
    END IF;

    UPDATE actividad_plan a
       SET actividad = left(x.value, 300)
      FROM jsonb_each_text(p_actividades) x
     WHERE a.practica_id = v_practica.id
       AND a.id::TEXT = x.key
       AND (v_practica.reanudacion IS NULL OR a.fecha >= v_practica.reanudacion)
       AND a.actividad IS DISTINCT FROM left(x.value, 300);
    GET DIAGNOSTICS v_cambios = ROW_COUNT;

    IF v_cambios > 0 THEN
        INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
        VALUES (p_usuario_id, 'ACTUALIZAR', 'practica', v_practica.id,
                format('%s actualizó su planificación (actividades modificadas: %s)',
                       v_practica.nombre_completo, v_cambios));
    END IF;
END;
$$;

-- P08 | Reparte otra vez las horas sin feriados y conserva las actividades en su orden
CREATE OR REPLACE PROCEDURE sp_regenerar_plan(
    p_usuario_id INTEGER, p_periodo_id INTEGER,
    INOUT p_fecha_fin DATE DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica    v_practica_detalle%ROWTYPE;
    v_actividades TEXT[];
    v_desde       DATE;
    v_dia         DATE;
    v_faltan      INTEGER;
    v_horas       INTEGER;
    v_n           INTEGER := 0;
BEGIN
    CALL sp_vincular_practica_estudiante(p_usuario_id, p_periodo_id);
    v_practica := fn_bloquear_practica_estudiante(p_usuario_id, p_periodo_id, ARRAY['asignado', 'en_practica']);
    IF NOT fn_plan_editable(v_practica.id) THEN
        RAISE EXCEPTION 'La planificación ya fue entregada. Si debes cambiarla, pide a la tutora que te devuelva el Anexo 2.';
    END IF;

    v_desde := coalesce(v_practica.reanudacion, v_practica.fecha_inicio);
    v_faltan := v_practica.horas_totales - v_practica.horas_reconocidas;
    p_fecha_fin := v_practica.fecha_fin;
    SELECT array_agg(a.actividad ORDER BY a.fecha) INTO v_actividades
      FROM actividad_plan a WHERE a.practica_id = v_practica.id AND a.fecha >= v_desde;
    DELETE FROM actividad_plan WHERE practica_id = v_practica.id AND fecha >= v_desde;

    v_dia := v_desde;
    WHILE v_faltan > 0 LOOP
        IF v_dia - v_practica.fecha_inicio > 365 THEN
            RAISE EXCEPTION 'Las prácticas deben completarse en un máximo de 12 meses: aumenta las horas diarias o los días.';
        END IF;
        IF strpos(v_practica.dias_laborales, extract(isodow FROM v_dia)::INTEGER::TEXT) > 0
           AND NOT EXISTS (SELECT 1 FROM feriado f WHERE f.fecha = v_dia) THEN
            v_n := v_n + 1;
            v_horas := least(v_practica.horas_diarias, v_faltan);
            INSERT INTO actividad_plan (practica_id, fecha, horas, actividad)
            VALUES (v_practica.id, v_dia, v_horas, coalesce(v_actividades[v_n], ''));
            v_faltan := v_faltan - v_horas;
            p_fecha_fin := v_dia;
        END IF;
        v_dia := v_dia + 1;
    END LOOP;

    UPDATE practica SET fecha_fin = p_fecha_fin WHERE id = v_practica.id;
    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'ACTUALIZAR', 'practica', v_practica.id,
            v_practica.nombre_completo || ' recalculó los días de su planificación');
END;
$$;

-- P09 | Sube un documento y reemplaza la versión anterior que siga sin revisar
CREATE OR REPLACE PROCEDURE sp_subir_documento(
    p_usuario_id INTEGER, p_periodo_id INTEGER, p_tipo TEXT, p_numero INTEGER, p_horas INTEGER,
    p_nombre_archivo TEXT, p_contenido BYTEA, p_hoy DATE,
    INOUT p_documento TEXT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_practica v_practica_detalle%ROWTYPE;
    v_problema TEXT;
    v_id       INTEGER;
BEGIN
    CALL sp_vincular_practica_estudiante(p_usuario_id, p_periodo_id);
    v_practica := fn_bloquear_practica_estudiante(p_usuario_id, p_periodo_id);

    SELECT f.nombre INTO p_documento
      FROM fn_documentos_estudiante(v_practica.id, p_hoy) f
     WHERE f.tipo = p_tipo AND f.numero = p_numero AND f.puede_subir;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ese documento no se puede subir en este momento.';
    END IF;
    IF p_tipo = 'anexo2' THEN
        SELECT r.problemas[1] INTO v_problema FROM fn_resumen_plan(v_practica.id) r;
        IF v_problema IS NOT NULL THEN
            RAISE EXCEPTION 'Antes de subir el Anexo 2 corrige tu planificación. %', v_problema;
        END IF;
    END IF;
    IF p_tipo <> 'ayudantia' THEN
        p_horas := NULL;
    ELSIF p_horas IS NULL OR p_horas NOT BETWEEN v_practica.horas_totales AND 5000 THEN
        RAISE EXCEPTION 'La ayudantía debe cubrir al menos % horas.', v_practica.horas_totales;
    END IF;

    DELETE FROM documento
     WHERE practica_id = v_practica.id AND tipo = p_tipo AND numero = p_numero AND estado = 'pendiente';
    INSERT INTO documento (practica_id, tipo, numero, horas, nombre_archivo, contenido, tamano_bytes)
    VALUES (v_practica.id, p_tipo, p_numero, p_horas, p_nombre_archivo, p_contenido, octet_length(p_contenido))
    RETURNING id INTO v_id;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (p_usuario_id, 'SUBIR', 'documento', v_id, p_documento || ' de ' || v_practica.nombre_completo);
END;
$$;

-- P10 | Deja constancia de un correo enviado o fallido
CREATE OR REPLACE PROCEDURE sp_registrar_notificacion(
    p_usuario_id INTEGER, p_correo TEXT, p_evento TEXT, p_asunto TEXT, p_cuerpo TEXT,
    p_estado TEXT, p_error TEXT, p_periodo_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO notificacion (usuario_id, correo, evento, asunto, cuerpo, estado, error, periodo_id)
    VALUES (p_usuario_id, p_correo, left(p_evento, 120), left(p_asunto, 200), p_cuerpo, p_estado, p_error, p_periodo_id);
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
        FOREACH v_objeto IN ARRAY ARRAY['v_practica_detalle', 'v_plan_actividad', 'v_documento_actual',
                                        'v_formato', 'v_tutor_academico_activo'] LOOP
            EXECUTE format('REVOKE ALL ON %I FROM %s', v_objeto, v_rol);
        END LOOP;
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN (
                'fn_practica_estudiante', 'fn_lugares_disponibles', 'fn_plan_editable', 'fn_resumen_plan',
                'fn_documentos_estudiante', 'fn_bloquear_practica_estudiante',
                'sp_vincular_practica_estudiante', 'sp_solicitar_correccion', 'sp_elegir_preferencia',
                'sp_solicitar_ayudantia', 'sp_retirar_ayudantia', 'sp_rechazar_practica', 'sp_guardar_plan',
                'sp_regenerar_plan', 'sp_subir_documento', 'sp_registrar_notificacion')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
