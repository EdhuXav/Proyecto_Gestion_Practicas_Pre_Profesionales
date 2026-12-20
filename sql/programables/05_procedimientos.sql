-- =====================================================================
-- 05_procedimientos.sql
-- 53 procedimientos almacenados, agrupados por módulo: toda escritura del sistema
-- pasa por ellos (CALL).
-- Orden de instalación: schema.sql, 04, 01, 02, 03 y 05.
-- Es repetible: no borra tablas ni registros.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- Portal del estudiante (core/views_estudiante.py)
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
-- Sesión, período, auditoría y correos, usados por todos los roles (core/auth.py y core/utils.py)
-- ---------------------------------------------------------------------

-- P11 | Deja constancia de una acción en la auditoría
CREATE OR REPLACE PROCEDURE sp_registrar_bitacora(
    p_usuario_id INTEGER, p_accion TEXT, p_entidad TEXT, p_entidad_id INTEGER, p_detalle TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle, fecha)
    VALUES (p_usuario_id, p_accion, p_entidad, p_entidad_id, p_detalle, now());
END;
$$;

-- P12 | Crea la sesión y registra el ingreso
CREATE OR REPLACE PROCEDURE sp_crear_sesion(
    p_token TEXT, p_usuario_id INTEGER, p_expira_en TIMESTAMPTZ, p_detalle TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO sesion (token, usuario_id, creada_en, expira_en)
    VALUES (p_token, p_usuario_id, now(), p_expira_en);
    CALL sp_registrar_bitacora(p_usuario_id, 'LOGIN', 'sesion', p_usuario_id, p_detalle);
END;
$$;

-- P13 | Elimina la sesión y, si existía, registra la salida
CREATE OR REPLACE PROCEDURE sp_cerrar_sesion(p_token TEXT, p_detalle TEXT)
LANGUAGE plpgsql AS $$
DECLARE
    v_usuario INTEGER;
BEGIN
    DELETE FROM sesion WHERE token = p_token::bpchar RETURNING usuario_id INTO v_usuario;
    IF FOUND THEN
        CALL sp_registrar_bitacora(v_usuario, 'LOGOUT', 'sesion', v_usuario, p_detalle);
    END IF;
END;
$$;

-- P14 | Guarda el resultado de reenviar un correo y suma un reintento
CREATE OR REPLACE PROCEDURE sp_reenviar_notificacion(
    p_notificacion_id INTEGER, p_estado TEXT, p_error TEXT,
    INOUT p_reintentos INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE notificacion
       SET estado = p_estado, error = p_error, reintentos = reintentos + 1
     WHERE id = p_notificacion_id
    RETURNING reintentos INTO p_reintentos;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La notificación seleccionada no existe.';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- Reglas del proceso de prácticas (core/flujo.py)
-- ---------------------------------------------------------------------

-- P15 | Crea los días de trabajo que cubren las horas, sin feriados ni días no laborables,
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

-- P16 | Pasa a la siguiente etapa si están aprobados todos los documentos de la actual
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

-- P17 | Devuelve un documento al estudiante con observaciones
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

-- P18 | Retira un expediente del listado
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
-- Páginas compartidas: inicio, expediente, matriz, imprevistos y descargas (core/views_comunes.py)
-- ---------------------------------------------------------------------

-- P19 | La coordinación devuelve el expediente a la etapa en que se corrigen los documentos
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

-- P20 | El estudiante reporta un imprevisto
CREATE OR REPLACE PROCEDURE sp_reportar_imprevisto(
    p_practica_id INTEGER, p_fecha DATE, p_descripcion TEXT, INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO imprevisto (practica_id, fecha, descripcion)
    VALUES (p_practica_id, p_fecha, p_descripcion)
    RETURNING id INTO p_id;
END;
$$;

-- P21 | El tutor laboral lo confirma o la tutora lo eleva, con las horas cumplidas y su nota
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

-- P22 | La coordinación lo resuelve. Si reconoce las horas, planifica las que faltan desde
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
-- Tutoría y coordinación de área (core/views_tutoria.py)
-- ---------------------------------------------------------------------

-- P23 | Crea una empresa o departamento (p_id NULL) o actualiza el existente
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

-- P24 | Crea un convenio (p_id NULL) o actualiza el existente, que no cambia de empresa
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

-- P25 | Crea la cuenta de un tutor laboral en su empresa. La contraseña llega ya cifrada.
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

-- P26 | Cambia el correo, la empresa y, si se envía, la contraseña de un tutor laboral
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

-- P27 | Activa o desactiva la cuenta de un tutor laboral
CREATE OR REPLACE PROCEDURE sp_cambiar_estado_tutor(p_tutor_id INTEGER, INOUT p_activo BOOLEAN)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE usuario SET activo = p_activo WHERE id = p_tutor_id AND rol = 'tutor_laboral';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El tutor seleccionado no existe.';
    END IF;
END;
$$;

-- P28 | Asigna el lugar de prácticas: ocupa un cupo del convenio vigente, reparte las horas desde la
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
           asignado_por = p_asignado_por, asignado_en = clock_timestamp(), fecha_inicio = p_inicio, fecha_fin = NULL,
           horas_diarias = p_horas_diarias, dias_laborales = p_dias, hora_entrada = p_entrada,
           estado = 'asignado', memo_inicio_id = NULL, horas_reconocidas = 0, reanudacion = NULL
     WHERE id = p_practica_id;

    DELETE FROM actividad_plan WHERE practica_id = p_practica_id;
    CALL sp_generar_plan(p_practica_id, p_inicio, v_practica.horas_totales::INTEGER, v_actividades, p_fecha_fin);
    IF (SELECT min(a.fecha) FROM actividad_plan a WHERE a.practica_id = p_practica_id) <> p_inicio THEN
        RAISE EXCEPTION 'La fecha de inicio cae en un feriado o en un día que no se trabaja.';
    END IF;
END;
$$;

-- P29 | Cambia el tutor laboral de un expediente
CREATE OR REPLACE PROCEDURE sp_cambiar_tutor_practica(p_practica_id INTEGER, p_tutor_id INTEGER)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE practica SET tutor_laboral_id = p_tutor_id WHERE id = p_practica_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El expediente no existe.';
    END IF;
END;
$$;

-- P30 | Reactiva un expediente retirado. Si ya tenía resolución de inicio continúa en prácticas,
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

-- P31 | Aprueba un documento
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

-- P32 | Emite un memo para varios estudiantes, que pasan a esperar su resolución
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

-- P33 | Registra una visita de seguimiento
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
-- Coordinación de carrera (core/views_coordinacion.py)
-- ---------------------------------------------------------------------

-- P34 | Crea los expedientes del listado, en su orden, y los enlaza a la cuenta del estudiante.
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

-- P35 | Quita del listado un expediente sin documentos ni resoluciones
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

-- P36 | Marca los expedientes como enviados a la tutora de prácticas
CREATE OR REPLACE PROCEDURE sp_enviar_listado(p_practicas INTEGER[])
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE practica SET enviado_en = now() WHERE id = ANY (p_practicas);
END;
$$;

-- P37 | Emite la resolución que espera el expediente y lo avanza: con el memo de inicio queda en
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

-- P38 | Sube un formato oficial o reemplaza el anterior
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

-- P39 | Quita un formato oficial
CREATE OR REPLACE PROCEDURE sp_quitar_formato(p_tipo TEXT)
LANGUAGE plpgsql AS $$
BEGIN
    DELETE FROM formato WHERE tipo = p_tipo;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ese formato no está cargado.';
    END IF;
END;
$$;

-- P40 | Guarda un feriado y cuenta las planificaciones sin entregar que tienen ese día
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

-- P41 | Quita un feriado
CREATE OR REPLACE PROCEDURE sp_quitar_feriado(p_fecha DATE)
LANGUAGE plpgsql AS $$
BEGIN
    DELETE FROM feriado WHERE fecha = p_fecha;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El feriado seleccionado no existe.';
    END IF;
END;
$$;

-- P42 | Aprueba o rechaza una solicitud de corrección. trg_solicitud_resolver comprueba que siga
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
-- Acceso, períodos, carreras, usuarios y auditoría (core/views.py)
-- ---------------------------------------------------------------------

-- P43 | Registro de un estudiante desde la página pública, con su anotación en la auditoría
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

-- P44 | Activa un período y cierra el que estaba activo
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

-- P45 | Cambia el estado de un período. Para activarlo usa sp_activar_periodo, que cierra el anterior.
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

-- P46 | Crea un período y, si se pide, lo activa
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

-- P47 | Actualiza un período que no esté cerrado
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

-- P48 | Crea una facultad
CREATE OR REPLACE PROCEDURE sp_crear_facultad(p_nombre TEXT, INOUT p_id INTEGER DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO facultad (nombre) VALUES (p_nombre) RETURNING id INTO p_id;
END;
$$;

-- P49 | Crea una carrera con sus requisitos.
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

-- P50 | Actualiza una carrera y sus requisitos; los crea si no tenía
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

-- P51 | Crea una cuenta de cualquier rol (los disparadores de usuario validan y normalizan)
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

-- P52 | Actualiza una cuenta. Sin p_password_hash conserva la contraseña. usuario_datos_fijos_trg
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

-- P53 | Activa o desactiva una cuenta y devuelve cómo quedó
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
        FOR v_objeto IN
            SELECT p.oid::regprocedure::TEXT
            FROM pg_proc p
            WHERE p.pronamespace = current_schema()::regnamespace
              AND p.proname IN ('sp_vincular_practica_estudiante', 'sp_solicitar_correccion',
                                'sp_elegir_preferencia', 'sp_solicitar_ayudantia', 'sp_retirar_ayudantia',
                                'sp_rechazar_practica', 'sp_guardar_plan', 'sp_regenerar_plan', 'sp_subir_documento',
                                'sp_registrar_notificacion', 'sp_registrar_bitacora', 'sp_crear_sesion',
                                'sp_cerrar_sesion', 'sp_reenviar_notificacion', 'sp_generar_plan',
                                'sp_avanzar_practica', 'sp_rechazar_documento', 'sp_retirar_practica',
                                'sp_devolver_practica', 'sp_reportar_imprevisto', 'sp_tramitar_imprevisto',
                                'sp_resolver_imprevisto', 'sp_guardar_empresa', 'sp_guardar_convenio',
                                'sp_crear_tutor_laboral', 'sp_actualizar_tutor_laboral', 'sp_cambiar_estado_tutor',
                                'sp_asignar_practica', 'sp_cambiar_tutor_practica', 'sp_reactivar_practica',
                                'sp_aprobar_documento', 'sp_crear_memo', 'sp_registrar_visita',
                                'sp_habilitar_practicas', 'sp_quitar_practica', 'sp_enviar_listado',
                                'sp_emitir_resolucion', 'sp_guardar_formato', 'sp_quitar_formato',
                                'sp_guardar_feriado', 'sp_quitar_feriado', 'sp_resolver_solicitud',
                                'sp_registrar_estudiante', 'sp_activar_periodo', 'sp_cambiar_estado_periodo',
                                'sp_crear_periodo', 'sp_actualizar_periodo', 'sp_crear_facultad', 'sp_crear_carrera',
                                'sp_actualizar_carrera', 'sp_crear_usuario', 'sp_actualizar_usuario',
                                'sp_cambiar_estado_usuario')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
