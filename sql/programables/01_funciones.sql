-- =====================================================================
-- 01_funciones.sql
-- 33 funciones de lectura, agrupadas por módulo.
-- Orden de instalación: schema.sql, 04, 01, 02, 03 y 05.
-- Es repetible: no borra tablas ni registros.
--
-- La fecha de hoy llega como parámetro (p_hoy) porque la conexión trabaja en UTC
-- y current_date cambiaría de día a las 19:00 de Ecuador.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- Generales
-- ---------------------------------------------------------------------

-- F01 | Comprueba una cédula ecuatoriana: provincia, tercer dígito y dígito verificador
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
-- Portal del estudiante (core/views_estudiante.py)
-- ---------------------------------------------------------------------

-- F02 | Expediente enviado del estudiante en un período, por su cuenta o su cédula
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

-- F03 | Departamentos internos y empresas con convenio vigente.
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

-- F04 | Se edita hasta entregar el Anexo 2 y, tras un imprevisto, desde que retoma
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

-- F05 | Horas planificadas y problemas que impiden entregar la planificación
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

-- F06 | Documentos que pide el proceso, con su última versión y si hoy se pueden subir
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

-- F07 | Uso interno de los procedimientos: bloquea el expediente y valida dueño y estado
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
-- Sesión, período, auditoría y correos, usados por todos los roles (core/auth.py y core/utils.py)
-- ---------------------------------------------------------------------

-- F08 | Usuario activo de una sesión vigente (sin la contraseña cifrada).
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

-- ---------------------------------------------------------------------
-- Reglas del proceso de prácticas (core/flujo.py)
-- ---------------------------------------------------------------------

-- F09 | Expedientes que puede ver un usuario según su rol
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

-- F10 | Bloquea un expediente del período para modificarlo y lo devuelve solo si el usuario puede verlo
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

-- F11 | Cupos ocupados de un convenio en un período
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

-- F12 | Documentos que esperan la revisión del usuario. Los documentos finales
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
-- Páginas compartidas: inicio, expediente, matriz, imprevistos y descargas (core/views_comunes.py)
-- ---------------------------------------------------------------------

-- F13 | Expedientes visibles para el usuario, contados por estado
CREATE OR REPLACE FUNCTION fn_estados_practicas(p_usuario_id INTEGER, p_periodo_id INTEGER)
RETURNS TABLE (estado TEXT, total INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT p.estado::TEXT, count(*)::INTEGER
    FROM fn_practicas_visibles(p_usuario_id, p_periodo_id) f
    JOIN practica p ON p.id = f.id
    GROUP BY p.estado;
$$;

-- F14 | Rango [desde, hasta) de los registros sin período propio: pertenecen al período que empezó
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

-- F15 | Seguimiento de los expedientes con resolución de inicio. Se pide un informe por cada mes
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

-- F16 | Pendientes de la página de inicio. Solo calcula los que corresponden al rol; el resto queda en NULL.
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

-- F17 | Archivo de un documento, solo si el usuario puede ver ese expediente
CREATE OR REPLACE FUNCTION fn_documento_descarga(p_usuario_id INTEGER, p_documento_id INTEGER)
RETURNS TABLE (tipo TEXT, numero INTEGER, cedula TEXT, contenido BYTEA)
LANGUAGE sql STABLE AS $$
    SELECT d.tipo::TEXT, d.numero::INTEGER, p.cedula::TEXT, d.contenido
    FROM documento d
    JOIN practica p ON p.id = d.practica_id
    WHERE d.id = p_documento_id
      AND p.id IN (SELECT f.id FROM fn_practicas_visibles(p_usuario_id, NULL, TRUE) f);
$$;

-- F18 | Archivo de un formato oficial
CREATE OR REPLACE FUNCTION fn_formato_archivo(p_tipo TEXT)
RETURNS TABLE (nombre_archivo TEXT, contenido BYTEA)
LANGUAGE sql STABLE AS $$
    SELECT f.nombre_archivo::TEXT, f.contenido FROM formato f WHERE f.tipo = p_tipo;
$$;

-- ---------------------------------------------------------------------
-- Tutoría y coordinación de área (core/views_tutoria.py)
-- ---------------------------------------------------------------------

-- F19 | Convenios a mostrar y sus cupos ocupados en el período. En un período de solo lectura,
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

-- F20 | Empresas a mostrar, con el convenio que termina más tarde. En un período de solo lectura,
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

-- F21 | Lugares que la tutora puede asignar: departamentos internos y empresas con un convenio que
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

-- F22 | Practicantes de cada tutor laboral en el período
CREATE OR REPLACE FUNCTION fn_practicantes_tutor(p_periodo_id INTEGER)
RETURNS TABLE (tutor_id INTEGER, total INTEGER)
LANGUAGE sql STABLE AS $$
    SELECT p.tutor_laboral_id, count(*)::INTEGER
    FROM practica p
    WHERE p.periodo_id = p_periodo_id AND p.tutor_laboral_id IS NOT NULL AND p.estado <> 'retirado'
    GROUP BY p.tutor_laboral_id;
$$;

-- F23 | Indica si el tutor tiene practicantes sin terminar, sin contar los de p_excepto_empresa
CREATE OR REPLACE FUNCTION fn_tutor_a_cargo(p_tutor_id INTEGER, p_excepto_empresa INTEGER DEFAULT NULL)
RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM practica p
        WHERE p.tutor_laboral_id = p_tutor_id
          AND p.estado IN ('asignado', 'docs_inicio', 'memo_inicio', 'en_practica', 'cierre')
          AND (p_excepto_empresa IS NULL OR p.empresa_id IS DISTINCT FROM p_excepto_empresa));
$$;

-- F24 | Indica si ya hay un usuario con esa cédula o ese correo (NULL no se compara)
CREATE OR REPLACE FUNCTION fn_usuario_registrado(p_cedula TEXT, p_correo TEXT, p_excluir INTEGER DEFAULT NULL)
RETURNS BOOLEAN
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM usuario u
        WHERE (u.cedula = p_cedula::BPCHAR OR lower(u.correo) = lower(p_correo))
          AND u.id IS DISTINCT FROM p_excluir);
$$;

-- F25 | Seguimiento: fn_practicas_en_curso con las horas que ya debieron cumplirse según la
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
-- Coordinación de carrera (core/views_coordinacion.py)
-- ---------------------------------------------------------------------

-- F26 | Comprueba las cédulas de un listado: si son válidas, si ya están en el período y si ya
--       cumplieron sus prácticas en cualquiera
CREATE OR REPLACE FUNCTION fn_verificar_cedulas(p_periodo_id INTEGER, p_cedulas TEXT[])
RETURNS TABLE (cedula TEXT, valida BOOLEAN, en_listado BOOLEAN, cumplida BOOLEAN)
LANGUAGE sql STABLE AS $$
    SELECT c.cedula, fn_validar_cedula(c.cedula),
           EXISTS (SELECT 1 FROM practica p WHERE p.cedula = c.cedula::BPCHAR AND p.periodo_id = p_periodo_id),
           EXISTS (SELECT 1 FROM practica p WHERE p.cedula = c.cedula::BPCHAR AND p.estado = 'finalizado')
    FROM (SELECT DISTINCT unnest(p_cedulas) AS cedula) c;
$$;

-- F27 | Quienes reciben el listado: los tutores académicos o, si no hay, los coordinadores de área
CREATE OR REPLACE FUNCTION fn_destinatarios_listado()
RETURNS TABLE (id INTEGER, nombres TEXT, correo TEXT)
LANGUAGE sql STABLE AS $$
    SELECT u.id, u.nombres::TEXT, u.correo::TEXT
    FROM usuario u
    WHERE u.activo
      AND u.rol = CASE WHEN EXISTS (SELECT 1 FROM usuario t WHERE t.rol = 'tutor_academico' AND t.activo)
                       THEN 'tutor_academico' ELSE 'coord_area' END;
$$;

-- F28 | Solicitudes del período. Las pendientes se ven en todo período editable. Sin período, o si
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

-- F29 | Notificaciones del período; las que no guardan período se ubican por su fecha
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
-- Acceso, períodos, carreras, usuarios y auditoría (core/views.py)
-- ---------------------------------------------------------------------

-- F30 | Datos para iniciar sesión. Es la única que devuelve la contraseña cifrada.
CREATE OR REPLACE FUNCTION fn_usuario_acceso(p_correo TEXT)
RETURNS TABLE (id INTEGER, rol TEXT, activo BOOLEAN, password_hash TEXT)
LANGUAGE sql STABLE AS $$
    SELECT u.id, u.rol::TEXT, u.activo, u.password_hash
    FROM usuario u
    WHERE lower(u.correo) = lower(p_correo);
$$;

-- F31 | Usuarios que contienen el texto en su nombre, cédula o correo. El texto se busca tal cual:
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

-- F32 | Auditoría filtrada por texto, acción y entidad, con las mismas reglas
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

-- F33 | Cantidad de estudiantes habilitados en cada período
CREATE OR REPLACE FUNCTION fn_practicas_por_periodo()
RETURNS TABLE (periodo_id INTEGER, estudiantes BIGINT)
LANGUAGE sql STABLE AS $$
    SELECT p.periodo_id, count(*)
    FROM practica p
    GROUP BY p.periodo_id;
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
              AND p.proname IN ('fn_validar_cedula', 'fn_practica_estudiante', 'fn_lugares_disponibles',
                                'fn_plan_editable', 'fn_resumen_plan', 'fn_documentos_estudiante',
                                'fn_bloquear_practica_estudiante', 'fn_usuario_sesion', 'fn_practicas_visibles',
                                'fn_bloquear_practica', 'fn_cupos_usados', 'fn_documentos_pendientes',
                                'fn_estados_practicas', 'fn_rango_periodo', 'fn_practicas_en_curso',
                                'fn_pendientes_inicio', 'fn_documento_descarga', 'fn_formato_archivo',
                                'fn_convenios_periodo', 'fn_empresas_periodo', 'fn_lugares_asignables',
                                'fn_practicantes_tutor', 'fn_tutor_a_cargo', 'fn_usuario_registrado',
                                'fn_seguimiento', 'fn_verificar_cedulas', 'fn_destinatarios_listado',
                                'fn_solicitudes_periodo', 'fn_notificaciones_periodo', 'fn_usuario_acceso',
                                'fn_buscar_usuarios', 'fn_buscar_bitacora', 'fn_practicas_por_periodo')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
