-- =====================================================================
-- 03_cursores.sql
-- 10 implementaciones con cursores explícitos
-- Plataforma de asignación y evaluación de prácticas preprofesionales
-- Se ejecuta en PostgreSQL (editor SQL de Supabase) después de 00_datos_prueba.sql.
-- Orden de ejecución: 01, 02, 03, 04, 05 y luego 06_pruebas.sql.
-- =====================================================================

-- ---------------------------------------------------------------------
-- C01 | Cursor: cur_sugerir_asignaciones
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_sugerir_asignaciones(p_convocatoria_id INTEGER, p_empresa_id INTEGER)
RETURNS TABLE (orden INTEGER, nombre_estudiante TEXT, cumple_requisito TEXT, resultado TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_inscritos CURSOR (cv INTEGER, em INTEGER) FOR
        SELECT i.id AS id_insc,
               u.apellidos || ' ' || u.nombres AS nombre,
               (SELECT v.cumple FROM verificacion v
                 WHERE v.inscripcion_id = i.id
                 ORDER BY v.verificado_en DESC, v.id DESC LIMIT 1) AS cumple,
               EXISTS (SELECT 1 FROM asignacion a
                        WHERE a.inscripcion_id = i.id AND a.vigente) AS asignado
        FROM inscripcion i
        JOIN usuario u ON u.id = i.estudiante_id
        WHERE i.convocatoria_id = cv AND i.empresa_id = em
        ORDER BY i.fecha_hora, i.id;
    r        RECORD;
    v_libres INTEGER := fn_vacantes_disponibles(p_convocatoria_id, p_empresa_id);
    v_orden  INTEGER := 0;
BEGIN
    OPEN c_inscritos(p_convocatoria_id, p_empresa_id);
    LOOP
        FETCH c_inscritos INTO r;
        EXIT WHEN NOT FOUND;
        v_orden := v_orden + 1;
        orden := v_orden;
        nombre_estudiante := r.nombre;
        cumple_requisito := CASE WHEN r.cumple IS NULL THEN 'sin verificar'
                                 WHEN r.cumple THEN 'si' ELSE 'no' END;
        IF r.asignado THEN
            resultado := 'YA ASIGNADO';
        ELSIF r.cumple IS NULL THEN
            resultado := 'SIN VERIFICAR';
        ELSIF NOT r.cumple THEN
            resultado := 'NO CUMPLE';
        ELSIF v_libres > 0 THEN
            resultado := 'ASIGNAR';
            v_libres := v_libres - 1;
        ELSE
            resultado := 'LISTA DE ESPERA';
        END IF;
        RETURN NEXT;
    END LOOP;
    CLOSE c_inscritos;
END;
$$;

-- ---------------------------------------------------------------------
-- C02 | Cursor: cur_inscritos_sin_verificar
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_inscritos_sin_verificar(p_convocatoria_id INTEGER)
RETURNS TABLE (id_inscripcion INTEGER, nombre_estudiante TEXT, nombre_empresa TEXT,
               dias_espera INTEGER, prioridad TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_pendientes CURSOR (cv INTEGER) FOR
        SELECT i.id AS id_insc, u.apellidos || ' ' || u.nombres AS nombre,
               e.nombre AS empresa, i.fecha_hora
        FROM inscripcion i
        JOIN usuario u ON u.id = i.estudiante_id
        JOIN empresa e ON e.id = i.empresa_id
        WHERE i.convocatoria_id = cv
          AND NOT EXISTS (SELECT 1 FROM verificacion v WHERE v.inscripcion_id = i.id)
        ORDER BY i.fecha_hora, i.id;
    r           RECORD;
    v_urgentes  INTEGER := 0;
    v_total     INTEGER := 0;
BEGIN
    OPEN c_pendientes(p_convocatoria_id);
    LOOP
        FETCH c_pendientes INTO r;
        EXIT WHEN NOT FOUND;
        v_total := v_total + 1;
        id_inscripcion := r.id_insc;
        nombre_estudiante := r.nombre;
        nombre_empresa := r.empresa;
        dias_espera := floor(extract(epoch FROM (now() - r.fecha_hora)) / 86400)::INTEGER;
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

    id_inscripcion := NULL;
    nombre_estudiante := 'TOTAL SIN VERIFICAR: ' || v_total;
    nombre_empresa := NULL;
    dias_espera := NULL;
    prioridad := v_urgentes || ' urgente(s)';
    RETURN NEXT;
END;
$$;

-- ---------------------------------------------------------------------
-- C03 | Cursor: cur_proponer_reubicacion
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_proponer_reubicacion(p_convocatoria_id INTEGER)
RETURNS TABLE (id_inscripcion INTEGER, nombre_estudiante TEXT, ciudad_estudiante TEXT,
               empresa_sugerida TEXT, criterio TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_pendientes CURSOR (cv INTEGER) FOR
        SELECT i.id AS id_insc, u.apellidos || ' ' || u.nombres AS nombre, u.ciudad AS ciudad_est
        FROM inscripcion i
        JOIN usuario u ON u.id = i.estudiante_id
        WHERE i.convocatoria_id = cv
          AND COALESCE((SELECT v.cumple FROM verificacion v
                         WHERE v.inscripcion_id = i.id
                         ORDER BY v.verificado_en DESC, v.id DESC LIMIT 1), FALSE)
          AND NOT EXISTS (SELECT 1 FROM asignacion a WHERE a.inscripcion_id = i.id AND a.vigente)
        ORDER BY i.fecha_hora, i.id;
    c_empresas CURSOR (cv INTEGER, ciu TEXT) FOR
        SELECT e.id AS id_emp, e.nombre AS nombre_emp, e.ciudad AS ciudad_emp
        FROM empresa e
        JOIN vacante va ON va.empresa_id = e.id AND va.convocatoria_id = cv
        WHERE fn_convenio_vigente(e.id)
        ORDER BY (e.ciudad = ciu) DESC, e.nombre;
    p        RECORD;
    e        RECORD;
    v_usadas JSONB := '{}'::JSONB;
    v_libres INTEGER;
BEGIN
    OPEN c_pendientes(p_convocatoria_id);
    LOOP
        FETCH c_pendientes INTO p;
        EXIT WHEN NOT FOUND;
        id_inscripcion := p.id_insc;
        nombre_estudiante := p.nombre;
        ciudad_estudiante := p.ciudad_est;
        empresa_sugerida := NULL;
        criterio := NULL;

        OPEN c_empresas(p_convocatoria_id, p.ciudad_est);
        LOOP
            FETCH c_empresas INTO e;
            EXIT WHEN NOT FOUND;
            v_libres := fn_vacantes_disponibles(p_convocatoria_id, e.id_emp)
                        - COALESCE((v_usadas ->> e.id_emp::TEXT)::INTEGER, 0);
            IF v_libres > 0 THEN
                empresa_sugerida := e.nombre_emp;
                criterio := CASE WHEN e.ciudad_emp = p.ciudad_est THEN 'misma ciudad' ELSE 'otra ciudad' END;
                v_usadas := jsonb_set(v_usadas, ARRAY[e.id_emp::TEXT],
                                      to_jsonb(COALESCE((v_usadas ->> e.id_emp::TEXT)::INTEGER, 0) + 1));
                EXIT;
            END IF;
        END LOOP;
        CLOSE c_empresas;

        IF empresa_sugerida IS NULL THEN
            empresa_sugerida := 'SIN VACANTE DISPONIBLE';
            criterio := '-';
        END IF;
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
        ORDER BY max(c.fecha_fin);
    r RECORD;
BEGIN
    OPEN c_convenios;
    LOOP
        FETCH c_convenios INTO r;
        EXIT WHEN NOT FOUND;
        nombre_empresa := r.empresa;
        vence_el := r.fin;
        dias_restantes := r.fin - current_date;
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
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_resumen_periodo(p_periodo_id INTEGER)
RETURNS TABLE (nombre_convocatoria TEXT, estado_convocatoria TEXT, inscritos INTEGER,
               asignados INTEGER, inscritos_acumulados INTEGER)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_convocatorias CURSOR (pid INTEGER) FOR
        SELECT c.id AS id_conv, c.nombre AS nombre_conv,
               fn_estado_convocatoria(c.apertura, c.cierre) AS estado_conv,
               (SELECT count(*) FROM inscripcion i WHERE i.convocatoria_id = c.id)::INTEGER AS n_inscritos,
               (SELECT count(*) FROM asignacion a
                  JOIN inscripcion i ON i.id = a.inscripcion_id
                 WHERE a.vigente AND i.convocatoria_id = c.id)::INTEGER AS n_asignados
        FROM convocatoria c
        WHERE c.periodo_id = pid
        ORDER BY c.apertura, c.id;
    r             RECORD;
    v_acum        INTEGER := 0;
    v_asig_total  INTEGER := 0;
BEGIN
    OPEN c_convocatorias(p_periodo_id);
    LOOP
        FETCH c_convocatorias INTO r;
        EXIT WHEN NOT FOUND;
        v_acum := v_acum + r.n_inscritos;
        v_asig_total := v_asig_total + r.n_asignados;
        nombre_convocatoria := r.nombre_conv;
        estado_convocatoria := r.estado_conv;
        inscritos := r.n_inscritos;
        asignados := r.n_asignados;
        inscritos_acumulados := v_acum;
        RETURN NEXT;
    END LOOP;
    CLOSE c_convocatorias;

    nombre_convocatoria := 'TOTAL DEL PERIODO';
    estado_convocatoria := NULL;
    inscritos := v_acum;
    asignados := v_asig_total;
    inscritos_acumulados := v_acum;
    RETURN NEXT;
END;
$$;

-- ---------------------------------------------------------------------
-- C06 | Cursor: cur_recordatorio_inscripcion
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_recordatorio_inscripcion(p_convocatoria_id INTEGER)
RETURNS TABLE (numero INTEGER, cedula_estudiante TEXT, nombre_estudiante TEXT, mensaje TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_estudiantes CURSOR (cv INTEGER) FOR
        SELECT u.cedula, u.apellidos || ' ' || u.nombres AS nombre, ca.nombre AS carrera
        FROM usuario u
        JOIN carrera ca ON ca.id = u.carrera_id
        WHERE u.rol = 'estudiante' AND u.activo
          AND EXISTS (SELECT 1 FROM convocatoria_carrera cc
                       WHERE cc.convocatoria_id = cv AND cc.carrera_id = u.carrera_id)
          AND NOT EXISTS (SELECT 1 FROM inscripcion i
                           WHERE i.convocatoria_id = cv AND i.estudiante_id = u.id)
        ORDER BY u.apellidos, u.nombres;
    r        RECORD;
    v_cierre TIMESTAMPTZ;
    v_n      INTEGER := 0;
BEGIN
    SELECT cierre INTO v_cierre FROM convocatoria WHERE id = p_convocatoria_id;
    OPEN c_estudiantes(p_convocatoria_id);
    LOOP
        FETCH c_estudiantes INTO r;
        EXIT WHEN NOT FOUND;
        v_n := v_n + 1;
        numero := v_n;
        cedula_estudiante := r.cedula;
        nombre_estudiante := r.nombre;
        mensaje := 'Recordatorio: inscríbase en prácticas de ' || r.carrera ||
                   ' hasta el ' || to_char(v_cierre, 'DD/MM/YYYY');
        RETURN NEXT;
    END LOOP;
    CLOSE c_estudiantes;
END;
$$;

-- ---------------------------------------------------------------------
-- C07 | Cursor: cur_ranking_empresas_evaluacion
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_ranking_empresas_evaluacion()
RETURNS TABLE (puesto INTEGER, nombre_empresa TEXT, evaluaciones INTEGER, promedio NUMERIC, categoria TEXT)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_empresas CURSOR FOR
        SELECT e.nombre AS empresa,
               count(ev.id)::INTEGER AS n,
               round(avg(CASE ev.valoracion WHEN 'muy bueno' THEN 5 WHEN 'bueno' THEN 4
                                            WHEN 'regular' THEN 3 WHEN 'malo' THEN 2 ELSE 1 END), 2) AS prom
        FROM evaluacion ev
        JOIN asignacion a ON a.id = ev.asignacion_id
        JOIN empresa e ON e.id = a.empresa_id
        GROUP BY e.id, e.nombre
        ORDER BY prom DESC, e.nombre;
    r RECORD;
    v_puesto INTEGER := 0;
BEGIN
    OPEN c_empresas;
    LOOP
        FETCH c_empresas INTO r;
        EXIT WHEN NOT FOUND;
        v_puesto := v_puesto + 1;
        puesto := v_puesto;
        nombre_empresa := r.empresa;
        evaluaciones := r.n;
        promedio := r.prom;
        categoria := CASE WHEN r.prom >= 4.5 THEN 'EXCELENTE'
                          WHEN r.prom >= 3.5 THEN 'BUENA'
                          WHEN r.prom >= 2.5 THEN 'REGULAR'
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
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION cur_empresas_de_ciudad(p_ciudad TEXT)
RETURNS TABLE (nombre_empresa TEXT, convocatorias_con_cupo INTEGER, vacantes_libres INTEGER)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    c_empresas CURSOR (ciu TEXT) FOR
        SELECT e.id AS id_emp, e.nombre AS nombre_emp
        FROM empresa e
        WHERE lower(e.ciudad) = lower(ciu) AND fn_convenio_vigente(e.id)
        ORDER BY e.nombre;
    c_convocatorias CURSOR (em INTEGER) FOR
        SELECT v.convocatoria_id AS id_conv
        FROM vacante v
        JOIN convocatoria c ON c.id = v.convocatoria_id
        WHERE v.empresa_id = em
          AND fn_estado_convocatoria(c.apertura, c.cierre) = 'abierta';
    e        RECORD;
    c        RECORD;
    v_libres INTEGER;
BEGIN
    OPEN c_empresas(p_ciudad);
    LOOP
        FETCH c_empresas INTO e;
        EXIT WHEN NOT FOUND;
        nombre_empresa := e.nombre_emp;
        convocatorias_con_cupo := 0;
        vacantes_libres := 0;

        OPEN c_convocatorias(e.id_emp);
        LOOP
            FETCH c_convocatorias INTO c;
            EXIT WHEN NOT FOUND;
            v_libres := fn_vacantes_disponibles(c.id_conv, e.id_emp);
            IF v_libres > 0 THEN
                convocatorias_con_cupo := convocatorias_con_cupo + 1;
                vacantes_libres := vacantes_libres + v_libres;
            END IF;
        END LOOP;
        CLOSE c_convocatorias;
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