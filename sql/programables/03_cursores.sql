-- =====================================================================
-- 03_cursores.sql
-- 10 funciones con cursores explícitos, sobre el modelo vigente.
-- Ninguna página las usa: son consultas de apoyo para el editor SQL (ejemplos en
-- sql/demo_cursores_disparadores.sql). Todas leen, salvo cur_depurar_sesiones, que borra
-- las sesiones vencidas.
-- Al funcionar usan fn_documentos_estudiante (10_estudiante.sql), fn_cupos_usados (12_flujo.sql)
-- y fn_lugares_asignables (14_tutoria.sql).
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- C01 | Cursor: cur_sugerir_asignaciones
--       Estudiantes que eligieron la empresa, en el orden del listado, y a
--       quiénes les alcanza el cupo.
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS cur_sugerir_asignaciones(INTEGER, INTEGER);
CREATE FUNCTION cur_sugerir_asignaciones(p_periodo_id INTEGER, p_empresa_id INTEGER)
RETURNS TABLE (orden INTEGER, nombre_estudiante TEXT, cumple_requisito TEXT, resultado TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_interesados CURSOR (per INTEGER, em INTEGER) FOR
        SELECT p.apellidos || ' ' || p.nombres AS nombre,
               p.semestre >= coalesce(q.semestre_minimo, 7) AS cumple,
               p.empresa_id IS NOT NULL AS asignado
        FROM practica p
        LEFT JOIN requisito_carrera q ON q.carrera_id = p.carrera_id
        WHERE p.periodo_id = per AND p.pref_empresa_id = em
          AND p.modalidad = 'empresa' AND p.estado <> 'retirado'
        ORDER BY p.id;
    r            RECORD;
    v_libres     INTEGER;
    v_asignable  BOOLEAN;
    v_orden      INTEGER := 0;
BEGIN
    -- libres es NULL cuando el convenio no tiene límite o el lugar es interno.
    SELECT l.libres INTO v_libres
    FROM fn_lugares_asignables(p_periodo_id, (now() AT TIME ZONE 'America/Guayaquil')::DATE) l
    WHERE l.id = p_empresa_id;
    v_asignable := FOUND;

    OPEN c_interesados(p_periodo_id, p_empresa_id);
    LOOP
        FETCH c_interesados INTO r;
        EXIT WHEN NOT FOUND;
        v_orden := v_orden + 1;
        orden := v_orden;
        nombre_estudiante := r.nombre;
        cumple_requisito := CASE WHEN r.cumple THEN 'si' ELSE 'no' END;
        IF r.asignado THEN
            resultado := 'YA ASIGNADO';
        ELSIF NOT r.cumple THEN
            resultado := 'NO CUMPLE';
        ELSIF v_asignable AND (v_libres IS NULL OR v_libres > 0) THEN
            resultado := 'ASIGNAR';
            v_libres := v_libres - 1;
        ELSE
            resultado := 'LISTA DE ESPERA';
        END IF;
        RETURN NEXT;
    END LOOP;
    CLOSE c_interesados;
END;
$$;

-- ---------------------------------------------------------------------
-- C02 | Cursor: cur_documentos_sin_revisar
--       Documentos pendientes de revisión, con su espera y una fila de total.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_documentos_sin_revisar(p_periodo_id INTEGER)
RETURNS TABLE (id_documento INTEGER, nombre_estudiante TEXT, documento_entregado TEXT,
               dias_espera INTEGER, prioridad TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_pendientes CURSOR (per INTEGER) FOR
        SELECT d.id AS id_doc, p.apellidos || ' ' || p.nombres AS nombre,
               d.tipo || CASE WHEN d.tipo = 'informe_mensual' THEN ' n.º ' || d.numero ELSE '' END AS documento,
               d.subido_en
        FROM documento d
        JOIN practica p ON p.id = d.practica_id
        WHERE p.periodo_id = per AND p.estado <> 'retirado' AND d.estado = 'pendiente'
        ORDER BY d.subido_en, d.id;
    r           RECORD;
    v_urgentes  INTEGER := 0;
    v_total     INTEGER := 0;
BEGIN
    OPEN c_pendientes(p_periodo_id);
    LOOP
        FETCH c_pendientes INTO r;
        EXIT WHEN NOT FOUND;
        v_total := v_total + 1;
        id_documento := r.id_doc;
        nombre_estudiante := r.nombre;
        documento_entregado := r.documento;
        dias_espera := floor(extract(epoch FROM (now() - r.subido_en)) / 86400)::INTEGER;
        IF dias_espera >= 5 THEN
            prioridad := 'URGENTE';
            v_urgentes := v_urgentes + 1;
        ELSIF dias_espera >= 2 THEN
            prioridad := 'NORMAL';
        ELSE
            prioridad := 'RECIENTE';
        END IF;
        RETURN NEXT;
    END LOOP;
    CLOSE c_pendientes;

    id_documento := NULL;
    nombre_estudiante := 'TOTAL SIN REVISAR: ' || v_total;
    documento_entregado := NULL;
    dias_espera := NULL;
    prioridad := v_urgentes || ' urgente(s)';
    RETURN NEXT;
END;
$$;

-- ---------------------------------------------------------------------
-- C03 | Cursor: cur_proponer_lugares
--       A cada estudiante que espera lugar le propone una empresa con cupo,
--       primero de su ciudad. Un cursor dentro de otro.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_proponer_lugares(p_periodo_id INTEGER)
RETURNS TABLE (id_practica INTEGER, nombre_estudiante TEXT, ciudad_estudiante TEXT,
               empresa_sugerida TEXT, criterio TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_pendientes CURSOR (per INTEGER) FOR
        SELECT p.id AS id_prac, p.apellidos || ' ' || p.nombres AS nombre, u.ciudad AS ciudad_est
        FROM practica p
        LEFT JOIN usuario u ON u.id = p.estudiante_id
        WHERE p.periodo_id = per AND p.modalidad = 'empresa' AND p.estado IN ('habilitado', 'preferencia')
        ORDER BY p.id;
    c_empresas CURSOR (per INTEGER, hoy DATE, ciu TEXT) FOR
        SELECT l.id AS id_emp, l.nombre AS nombre_emp, l.libres,
               coalesce(lower(l.ciudad) = lower(ciu), FALSE) AS misma_ciudad
        FROM fn_lugares_asignables(per, hoy) l
        WHERE NOT l.es_interna
        ORDER BY coalesce(lower(l.ciudad) = lower(ciu), FALSE) DESC, l.nombre, l.id;
    p        RECORD;
    e        RECORD;
    v_hoy    DATE  := (now() AT TIME ZONE 'America/Guayaquil')::DATE;
    v_usadas JSONB := '{}'::JSONB;   -- cupos ya propuestos en este recorrido
    v_n      INTEGER;
BEGIN
    OPEN c_pendientes(p_periodo_id);
    LOOP
        FETCH c_pendientes INTO p;
        EXIT WHEN NOT FOUND;
        id_practica := p.id_prac;
        nombre_estudiante := p.nombre;
        ciudad_estudiante := p.ciudad_est;
        empresa_sugerida := 'SIN CUPO DISPONIBLE';
        criterio := '-';

        OPEN c_empresas(p_periodo_id, v_hoy, p.ciudad_est);
        LOOP
            FETCH c_empresas INTO e;
            EXIT WHEN NOT FOUND;
            v_n := coalesce((v_usadas ->> e.id_emp::TEXT)::INTEGER, 0);
            IF e.libres IS NULL OR e.libres > v_n THEN
                empresa_sugerida := e.nombre_emp;
                criterio := CASE WHEN e.misma_ciudad THEN 'misma ciudad' ELSE 'otra ciudad' END;
                v_usadas := v_usadas || jsonb_build_object(e.id_emp::TEXT, v_n + 1);
                EXIT;
            END IF;
        END LOOP;
        CLOSE c_empresas;
        RETURN NEXT;
    END LOOP;
    CLOSE c_pendientes;
END;
$$;

-- ---------------------------------------------------------------------
-- C04 | Cursor: cur_convenios_por_vencer
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_convenios_por_vencer(p_dias INTEGER DEFAULT 30)
RETURNS TABLE (nombre_empresa TEXT, vence_el DATE, dias_restantes INTEGER, alerta TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_convenios CURSOR FOR
        SELECT e.nombre AS empresa, max(c.fecha_fin) AS fin
        FROM empresa e
        JOIN convenio c ON c.empresa_id = e.id
        GROUP BY e.id, e.nombre
        ORDER BY max(c.fecha_fin), e.nombre;
    r     RECORD;
    v_hoy DATE := (now() AT TIME ZONE 'America/Guayaquil')::DATE;
BEGIN
    OPEN c_convenios;
    LOOP
        FETCH c_convenios INTO r;
        EXIT WHEN NOT FOUND;
        nombre_empresa := r.empresa;
        vence_el := r.fin;
        dias_restantes := r.fin - v_hoy;
        IF dias_restantes < 0 THEN
            alerta := 'VENCIDO';
        ELSIF dias_restantes <= 7 THEN
            alerta := 'CRITICO';
        ELSIF dias_restantes <= p_dias THEN
            alerta := 'POR VENCER';
        ELSE
            CONTINUE;
        END IF;
        RETURN NEXT;
    END LOOP;
    CLOSE c_convenios;
END;
$$;

-- ---------------------------------------------------------------------
-- C05 | Cursor: cur_resumen_periodo
--       Estudiantes de cada carrera en el período, con acumulado y total.
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS cur_resumen_periodo(INTEGER);
CREATE FUNCTION cur_resumen_periodo(p_periodo_id INTEGER)
RETURNS TABLE (nombre_carrera TEXT, habilitados INTEGER, con_lugar INTEGER, finalizados INTEGER,
               retirados INTEGER, habilitados_acumulados INTEGER)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_carreras CURSOR (per INTEGER) FOR
        SELECT c.nombre,
               count(*)::INTEGER AS n_habilitados,
               (count(*) FILTER (WHERE p.empresa_id IS NOT NULL AND p.estado <> 'retirado'))::INTEGER AS n_lugar,
               (count(*) FILTER (WHERE p.estado = 'finalizado'))::INTEGER AS n_finalizados,
               (count(*) FILTER (WHERE p.estado = 'retirado'))::INTEGER AS n_retirados
        FROM practica p
        JOIN carrera c ON c.id = p.carrera_id
        WHERE p.periodo_id = per
        GROUP BY c.id, c.nombre
        ORDER BY c.nombre, c.id;
    r              RECORD;
    v_acum         INTEGER := 0;
    v_lugar        INTEGER := 0;
    v_finalizados  INTEGER := 0;
    v_retirados    INTEGER := 0;
BEGIN
    OPEN c_carreras(p_periodo_id);
    LOOP
        FETCH c_carreras INTO r;
        EXIT WHEN NOT FOUND;
        v_acum := v_acum + r.n_habilitados;
        v_lugar := v_lugar + r.n_lugar;
        v_finalizados := v_finalizados + r.n_finalizados;
        v_retirados := v_retirados + r.n_retirados;
        nombre_carrera := r.nombre;
        habilitados := r.n_habilitados;
        con_lugar := r.n_lugar;
        finalizados := r.n_finalizados;
        retirados := r.n_retirados;
        habilitados_acumulados := v_acum;
        RETURN NEXT;
    END LOOP;
    CLOSE c_carreras;

    nombre_carrera := 'TOTAL DEL PERIODO';
    habilitados := v_acum;
    con_lugar := v_lugar;
    finalizados := v_finalizados;
    retirados := v_retirados;
    habilitados_acumulados := v_acum;
    RETURN NEXT;
END;
$$;

-- ---------------------------------------------------------------------
-- C06 | Cursor: cur_recordatorio_estudiantes
--       A quién recordar y qué le falta: elegir lugar, entregar un documento
--       o corregir uno devuelto.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_recordatorio_estudiantes(p_periodo_id INTEGER)
RETURNS TABLE (numero INTEGER, cedula_estudiante TEXT, nombre_estudiante TEXT, mensaje TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_estudiantes CURSOR (per INTEGER) FOR
        SELECT p.id, p.cedula, p.apellidos || ' ' || p.nombres AS nombre, p.estado
        FROM practica p
        WHERE p.periodo_id = per AND p.enviado_en IS NOT NULL
          AND p.estado IN ('habilitado', 'asignado', 'en_practica', 'ayudantia')
        ORDER BY p.apellidos, p.nombres, p.id;
    r       RECORD;
    v_hoy   DATE := (now() AT TIME ZONE 'America/Guayaquil')::DATE;
    v_falta TEXT;
    v_n     INTEGER := 0;
BEGIN
    OPEN c_estudiantes(p_periodo_id);
    LOOP
        FETCH c_estudiantes INTO r;
        EXIT WHEN NOT FOUND;
        IF r.estado = 'habilitado' THEN
            v_falta := 'elegir su lugar de prácticas';
        ELSE
            SELECT string_agg(CASE d.doc_estado WHEN 'rechazado' THEN 'corregir ' ELSE 'entregar ' END || d.nombre, '; '
                              ORDER BY d.orden)
              INTO v_falta
              FROM fn_documentos_estudiante(r.id, v_hoy) WITH ORDINALITY
                   AS d (tipo, numero, nombre, etapa, espera, puede_subir, doc_id, doc_estado, doc_observacion, orden)
             WHERE d.puede_subir AND d.doc_estado IS DISTINCT FROM 'pendiente';
        END IF;
        CONTINUE WHEN v_falta IS NULL;
        v_n := v_n + 1;
        numero := v_n;
        cedula_estudiante := r.cedula;
        nombre_estudiante := r.nombre;
        mensaje := 'Recordatorio, le falta: ' || v_falta;
        RETURN NEXT;
    END LOOP;
    CLOSE c_estudiantes;
END;
$$;

-- ---------------------------------------------------------------------
-- C07 | Cursor: cur_ranking_empresas_visitas
--       Empresas según el porcentaje de visitas en que el estudiante cumplía.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_ranking_empresas_visitas()
RETURNS TABLE (puesto INTEGER, nombre_empresa TEXT, visitas INTEGER, porcentaje_cumple NUMERIC, categoria TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_empresas CURSOR FOR
        SELECT e.nombre AS empresa, count(*)::INTEGER AS n,
               round(100.0 * count(*) FILTER (WHERE v.cumple) / count(*), 2) AS pct
        FROM visita v
        JOIN practica p ON p.id = v.practica_id
        JOIN empresa e  ON e.id = p.empresa_id
        GROUP BY e.id, e.nombre
        ORDER BY pct DESC, n DESC, e.nombre, e.id;
    r        RECORD;
    v_puesto INTEGER := 0;
BEGIN
    OPEN c_empresas;
    LOOP
        FETCH c_empresas INTO r;
        EXIT WHEN NOT FOUND;
        v_puesto := v_puesto + 1;
        puesto := v_puesto;
        nombre_empresa := r.empresa;
        visitas := r.n;
        porcentaje_cumple := r.pct;
        categoria := CASE WHEN r.pct >= 90 THEN 'EXCELENTE'
                          WHEN r.pct >= 75 THEN 'BUENA'
                          WHEN r.pct >= 50 THEN 'REGULAR'
                          ELSE 'DEFICIENTE' END;
        RETURN NEXT;
    END LOOP;
    CLOSE c_empresas;
END;
$$;

-- ---------------------------------------------------------------------
-- C08 | Cursor: cur_revisar_solicitudes
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_revisar_solicitudes()
RETURNS TABLE (id_solicitud INTEGER, nombre_estudiante TEXT, campo_a_corregir TEXT,
               dias_pendiente INTEGER, dictamen TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_solicitudes CURSOR FOR
        SELECT s.id AS id_sol, u.apellidos || ' ' || u.nombres AS nombre, s.campo, s.valor_nuevo,
               s.valor_anterior, s.estudiante_id, s.creada_en
        FROM solicitud_correccion s
        JOIN usuario u ON u.id = s.estudiante_id
        WHERE s.estado = 'pendiente'
        ORDER BY s.creada_en, s.id;
    r RECORD;
BEGIN
    OPEN c_solicitudes;
    LOOP
        FETCH c_solicitudes INTO r;
        EXIT WHEN NOT FOUND;
        id_solicitud := r.id_sol;
        nombre_estudiante := r.nombre;
        campo_a_corregir := r.campo;
        dias_pendiente := floor(extract(epoch FROM (now() - r.creada_en)) / 86400)::INTEGER;

        IF btrim(r.valor_nuevo) = '' OR r.valor_nuevo = r.valor_anterior THEN
            dictamen := 'RECHAZAR: el valor nuevo no cambia el dato';
        ELSIF r.campo = 'cedula' AND NOT fn_validar_cedula(r.valor_nuevo) THEN
            dictamen := 'RECHAZAR: cédula inválida';
        ELSIF r.campo = 'cedula' AND EXISTS (SELECT 1 FROM usuario x
                                              WHERE x.cedula = r.valor_nuevo AND x.id <> r.estudiante_id) THEN
            dictamen := 'CONFLICTO: la cédula ya está registrada';
        ELSIF r.campo = 'carrera' AND NOT EXISTS (SELECT 1 FROM carrera WHERE id::TEXT = r.valor_nuevo) THEN
            dictamen := 'RECHAZAR: la carrera no existe';
        ELSE
            dictamen := 'APROBABLE';
        END IF;
        RETURN NEXT;
    END LOOP;
    CLOSE c_solicitudes;
END;
$$;

-- ---------------------------------------------------------------------
-- C09 | Cursor: cur_empresas_de_ciudad
--       Empresas de la ciudad con convenio sin vencer, cuántos convenios
--       tienen cupo y los cupos libres (vacío = sin límite). Un cursor dentro
--       de otro.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_empresas_de_ciudad(p_ciudad TEXT, p_periodo_id INTEGER)
RETURNS TABLE (nombre_empresa TEXT, convenios_con_cupo INTEGER, cupos_libres INTEGER)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_empresas CURSOR (ciu TEXT, hoy DATE) FOR
        SELECT e.id AS id_emp, e.nombre AS nombre_emp
        FROM empresa e
        WHERE lower(e.ciudad) = lower(btrim(ciu)) AND NOT e.es_interna
          AND EXISTS (SELECT 1 FROM convenio c WHERE c.empresa_id = e.id AND c.fecha_fin >= hoy)
        ORDER BY e.nombre, e.id;
    c_convenios CURSOR (em INTEGER, hoy DATE) FOR
        SELECT c.id AS id_conv, c.cupos
        FROM convenio c
        WHERE c.empresa_id = em AND c.fecha_fin >= hoy
        ORDER BY c.id;
    e            RECORD;
    c            RECORD;
    v_hoy        DATE := (now() AT TIME ZONE 'America/Guayaquil')::DATE;
    v_libres     INTEGER;
    v_sin_limite BOOLEAN;
BEGIN
    OPEN c_empresas(p_ciudad, v_hoy);
    LOOP
        FETCH c_empresas INTO e;
        EXIT WHEN NOT FOUND;
        nombre_empresa := e.nombre_emp;
        convenios_con_cupo := 0;
        cupos_libres := 0;
        v_sin_limite := FALSE;

        OPEN c_convenios(e.id_emp, v_hoy);
        LOOP
            FETCH c_convenios INTO c;
            EXIT WHEN NOT FOUND;
            IF coalesce(c.cupos, 0) = 0 THEN
                v_sin_limite := TRUE;
                convenios_con_cupo := convenios_con_cupo + 1;
            ELSE
                v_libres := c.cupos - fn_cupos_usados(c.id_conv, p_periodo_id);
                IF v_libres > 0 THEN
                    convenios_con_cupo := convenios_con_cupo + 1;
                    cupos_libres := cupos_libres + v_libres;
                END IF;
            END IF;
        END LOOP;
        CLOSE c_convenios;

        IF v_sin_limite THEN
            cupos_libres := NULL;
        END IF;
        RETURN NEXT;
    END LOOP;
    CLOSE c_empresas;
END;
$$;

-- ---------------------------------------------------------------------
-- C10 | Cursor: cur_depurar_sesiones
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_depurar_sesiones()
RETURNS INTEGER
LANGUAGE plpgsql AS $$
DECLARE
    c_vencidas CURSOR FOR
        SELECT token FROM sesion WHERE expira_en < now() FOR UPDATE;
    r          RECORD;
    v_borradas INTEGER := 0;
BEGIN
    OPEN c_vencidas;
    LOOP
        FETCH c_vencidas INTO r;
        EXIT WHEN NOT FOUND;
        DELETE FROM sesion WHERE CURRENT OF c_vencidas;
        v_borradas := v_borradas + 1;
    END LOOP;
    CLOSE c_vencidas;

    INSERT INTO bitacora (usuario_id, accion, entidad, detalle)
    VALUES (NULL, 'DEPURAR', 'sesion', v_borradas || ' sesion(es) vencida(s) eliminada(s)');
    RETURN v_borradas;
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
              AND p.proname IN ('cur_sugerir_asignaciones', 'cur_documentos_sin_revisar', 'cur_proponer_lugares',
                                'cur_convenios_por_vencer', 'cur_resumen_periodo', 'cur_recordatorio_estudiantes',
                                'cur_ranking_empresas_visitas', 'cur_revisar_solicitudes', 'cur_empresas_de_ciudad',
                                'cur_depurar_sesiones')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
