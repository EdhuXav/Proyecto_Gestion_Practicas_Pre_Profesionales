-- =====================================================================
-- 02_disparadores.sql
-- 10 disparadores (T01 a T10) con sus funciones y la regla de datos fijos (T11), sobre
-- usuario, practica, resolucion, documento, visita y solicitud_correccion.
-- Orden de instalación: schema.sql, 04, 01, 02, 03 y 05.
-- Es repetible: no borra tablas ni registros.
-- Ejemplos de cada uno: sql/demo_cursores_disparadores.sql.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- T01 | Disparador: trg_usuario_validar_cedula
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_usuario_validar_cedula()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.rol = 'estudiante' AND NOT fn_validar_cedula(NEW.cedula) THEN
        RAISE EXCEPTION 'La cédula % no es válida (provincia, tercer dígito o dígito verificador incorrectos).',
            NEW.cedula;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_usuario_validar_cedula ON usuario;
CREATE TRIGGER trg_usuario_validar_cedula
    BEFORE INSERT ON usuario
    FOR EACH ROW EXECUTE FUNCTION tf_usuario_validar_cedula();

-- ---------------------------------------------------------------------
-- T02 | Disparador: trg_usuario_normalizar
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_usuario_normalizar()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    NEW.correo    := lower(btrim(NEW.correo));
    NEW.nombres   := initcap(btrim(regexp_replace(NEW.nombres,   '\s+', ' ', 'g')));
    NEW.apellidos := initcap(btrim(regexp_replace(NEW.apellidos, '\s+', ' ', 'g')));
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_usuario_normalizar ON usuario;
CREATE TRIGGER trg_usuario_normalizar
    BEFORE INSERT ON usuario
    FOR EACH ROW EXECUTE FUNCTION tf_usuario_normalizar();

-- ---------------------------------------------------------------------
-- T03 | Disparador: trg_practica_validar
--       Solo se habilita en un período abierto, con el semestre mínimo de la
--       carrera y enlazado a una cuenta de estudiante.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_practica_validar()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_periodo periodo%ROWTYPE;
    v_minimo  INTEGER;
    v_rol     TEXT;
BEGIN
    SELECT * INTO v_periodo FROM periodo WHERE id = NEW.periodo_id;
    IF v_periodo.estado = 'cerrado'
       OR (v_periodo.estado <> 'activo' AND v_periodo.fecha_fin < (now() AT TIME ZONE 'America/Guayaquil')::DATE) THEN
        RAISE EXCEPTION 'El período "%" ya terminó y no admite estudiantes nuevos.', v_periodo.nombre;
    END IF;

    SELECT semestre_minimo INTO v_minimo FROM requisito_carrera WHERE carrera_id = NEW.carrera_id;
    v_minimo := coalesce(v_minimo, 7);
    IF NEW.semestre < v_minimo THEN
        RAISE EXCEPTION '% % debe estar al menos en semestre %.', NEW.apellidos, NEW.nombres, v_minimo;
    END IF;

    IF NEW.estudiante_id IS NOT NULL THEN
        SELECT rol INTO v_rol FROM usuario WHERE id = NEW.estudiante_id;
        IF v_rol IS DISTINCT FROM 'estudiante' THEN
            RAISE EXCEPTION 'El expediente solo puede enlazarse a una cuenta de estudiante.';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_practica_validar ON practica;
CREATE TRIGGER trg_practica_validar
    BEFORE INSERT ON practica
    FOR EACH ROW EXECUTE FUNCTION tf_practica_validar();

-- ---------------------------------------------------------------------
-- T04 | Disparador: trg_practica_hay_cupo
--       El convenio debe tener cupo en el período al asignarlo o al
--       reactivar un expediente retirado.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_practica_hay_cupo()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_cupos   INTEGER;
    v_empresa TEXT;
BEGIN
    IF NEW.convenio_id IS NULL OR NEW.estado = 'retirado' THEN
        RETURN NEW;
    END IF;
    IF TG_OP = 'UPDATE' AND OLD.estado <> 'retirado'
       AND (NEW.convenio_id, NEW.periodo_id) IS NOT DISTINCT FROM (OLD.convenio_id, OLD.periodo_id) THEN
        RETURN NEW;   -- ya ocupaba ese cupo
    END IF;

    -- Se bloquea el convenio para que dos asignaciones a la vez no ocupen el mismo cupo.
    SELECT c.cupos, e.nombre INTO v_cupos, v_empresa
    FROM convenio c JOIN empresa e ON e.id = c.empresa_id
    WHERE c.id = NEW.convenio_id
    FOR UPDATE OF c;
    IF v_cupos > 0 AND fn_cupos_usados(NEW.convenio_id, NEW.periodo_id, NEW.id) >= v_cupos THEN
        RAISE EXCEPTION 'El convenio de % ya tiene todos sus cupos ocupados en este período.', v_empresa;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_practica_hay_cupo ON practica;
CREATE TRIGGER trg_practica_hay_cupo
    BEFORE INSERT OR UPDATE OF convenio_id, periodo_id, estado ON practica
    FOR EACH ROW EXECUTE FUNCTION tf_practica_hay_cupo();

-- ---------------------------------------------------------------------
-- T05 | Disparador: trg_resolucion_requiere_memo
--       La resolución solo se emite si el expediente la espera y tiene su
--       memo. La ayudantía de cátedra no lleva memo.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_resolucion_requiere_memo()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_practica practica%ROWTYPE;
BEGIN
    SELECT * INTO v_practica FROM practica WHERE id = NEW.practica_id;
    IF v_practica.estado IS DISTINCT FROM 'memo_' || NEW.tipo THEN
        RAISE EXCEPTION 'El expediente no espera una resolución de % (estado: %).', NEW.tipo, v_practica.estado;
    END IF;
    IF v_practica.modalidad <> 'ayudantia'
       AND (CASE NEW.tipo WHEN 'inicio' THEN v_practica.memo_inicio_id ELSE v_practica.memo_fin_id END) IS NULL THEN
        RAISE EXCEPTION 'El expediente no tiene memo de %.', NEW.tipo;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_resolucion_requiere_memo ON resolucion;
CREATE TRIGGER trg_resolucion_requiere_memo
    BEFORE INSERT ON resolucion
    FOR EACH ROW EXECUTE FUNCTION tf_resolucion_requiere_memo();

-- ---------------------------------------------------------------------
-- T06 | Disparador: trg_documento_calcular
--       El tamaño se calcula del archivo recibido (la tabla limita a 5 MB) y
--       las horas solo se guardan en la ayudantía.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_documento_calcular()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    NEW.tamano_bytes := octet_length(NEW.contenido);
    IF NEW.tipo <> 'ayudantia' THEN
        NEW.horas := NULL;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_documento_calcular ON documento;
CREATE TRIGGER trg_documento_calcular
    BEFORE INSERT ON documento
    FOR EACH ROW EXECUTE FUNCTION tf_documento_calcular();

-- ---------------------------------------------------------------------
-- T07 | Disparador: trg_practica_reubicar
--       Al reasignar con otro lugar, tutor, fecha u horario, los documentos
--       entregados quedan con datos anteriores y se devuelven. Cambiar solo
--       el tutor laboral no es una reasignación (asignado_en no cambia).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_practica_reubicar()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE documento
       SET estado = 'rechazado',
           observacion = 'Cambiaron los datos de tu asignación: vuelve a generar y firmar el documento.'
     WHERE practica_id = NEW.id AND estado <> 'rechazado';
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_practica_reubicar ON practica;
CREATE TRIGGER trg_practica_reubicar
    AFTER UPDATE OF asignado_en ON practica
    FOR EACH ROW
    WHEN (NEW.estado = 'asignado' AND NEW.asignado_en IS DISTINCT FROM OLD.asignado_en
          AND (NEW.empresa_id, NEW.tutor_laboral_id, NEW.fecha_inicio, NEW.horas_diarias, NEW.dias_laborales, NEW.hora_entrada)
              IS DISTINCT FROM
              (OLD.empresa_id, OLD.tutor_laboral_id, OLD.fecha_inicio, OLD.horas_diarias, OLD.dias_laborales, OLD.hora_entrada))
    EXECUTE FUNCTION tf_practica_reubicar();

-- ---------------------------------------------------------------------
-- T08 | Disparador: trg_visita_validar
--       Solo se visita una práctica en curso, entre su inicio y hoy.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_visita_validar()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_practica practica%ROWTYPE;
BEGIN
    SELECT * INTO v_practica FROM practica WHERE id = NEW.practica_id;
    IF v_practica.estado IS NULL OR v_practica.estado NOT IN ('en_practica', 'cierre') THEN
        RAISE EXCEPTION 'Solo se registran visitas de prácticas en curso (estado: %).', v_practica.estado;
    END IF;
    IF NEW.fecha NOT BETWEEN v_practica.fecha_inicio AND (now() AT TIME ZONE 'America/Guayaquil')::DATE THEN
        RAISE EXCEPTION 'La fecha de la visita debe estar entre el inicio de las prácticas y hoy.';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_visita_validar ON visita;
CREATE TRIGGER trg_visita_validar
    BEFORE INSERT ON visita
    FOR EACH ROW EXECUTE FUNCTION tf_visita_validar();

-- ---------------------------------------------------------------------
-- T09 | Disparador: trg_practica_bitacora
--       Deja en la auditoría cada cambio de estado, también los automáticos.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_practica_bitacora()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (NULL, 'CAMBIAR ESTADO', 'practica', NEW.id,
            format('%s %s: %s → %s', NEW.apellidos, NEW.nombres, OLD.estado, NEW.estado));
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_practica_bitacora ON practica;
CREATE TRIGGER trg_practica_bitacora
    AFTER UPDATE OF estado ON practica
    FOR EACH ROW
    WHEN (NEW.estado IS DISTINCT FROM OLD.estado)
    EXECUTE FUNCTION tf_practica_bitacora();

-- ---------------------------------------------------------------------
-- T10 | Disparador: trg_solicitud_resolver
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_solicitud_resolver()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_rol TEXT;
BEGIN
    IF OLD.estado <> 'pendiente' THEN
        RAISE EXCEPTION 'La solicitud % ya fue resuelta (%).', OLD.id, OLD.estado;
    END IF;
    IF NEW.estado = 'pendiente' THEN
        RETURN NEW;
    END IF;

    SELECT rol INTO v_rol FROM usuario WHERE id = NEW.resuelta_por;
    IF v_rol IS DISTINCT FROM 'coordinador' THEN
        RAISE EXCEPTION 'Solo un coordinador puede resolver solicitudes de corrección.';
    END IF;
    NEW.resuelta_en := now();

    IF NEW.estado = 'aprobada' THEN
        PERFORM set_config('app.permitir_correccion', 'on', true);
        UPDATE usuario
           SET cedula     = CASE WHEN NEW.campo = 'cedula'    THEN NEW.valor_nuevo ELSE cedula::TEXT END,
               nombres    = CASE WHEN NEW.campo = 'nombres'   THEN NEW.valor_nuevo ELSE nombres END,
               apellidos  = CASE WHEN NEW.campo = 'apellidos' THEN NEW.valor_nuevo ELSE apellidos END,
               carrera_id = CASE WHEN NEW.campo = 'carrera'   THEN NEW.valor_nuevo::INTEGER ELSE carrera_id END
         WHERE id = NEW.estudiante_id;
        PERFORM set_config('app.permitir_correccion', 'off', true);
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_solicitud_resolver ON solicitud_correccion;
CREATE TRIGGER trg_solicitud_resolver
    BEFORE UPDATE OF estado ON solicitud_correccion
    FOR EACH ROW EXECUTE FUNCTION tf_solicitud_resolver();

-- ---------------------------------------------------------------------
-- T11 | Disparador: usuario_datos_fijos_trg
--       Regla de datos fijos: tras el registro no se modifican cédula, nombres,
--       apellidos ni carrera. Solo una corrección aprobada puede cambiarlos
--       (la aplicación activa app.permitir_correccion dentro de su transacción).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION usuario_datos_fijos() RETURNS trigger AS $$
BEGIN
    IF current_setting('app.permitir_correccion', true) IS DISTINCT FROM 'on' THEN
        IF NEW.cedula    IS DISTINCT FROM OLD.cedula
        OR NEW.nombres   IS DISTINCT FROM OLD.nombres
        OR NEW.apellidos IS DISTINCT FROM OLD.apellidos
        OR NEW.carrera_id IS DISTINCT FROM OLD.carrera_id THEN
            RAISE EXCEPTION 'Los datos de registro (cédula, nombres, apellidos y carrera) no pueden modificarse; solicite una corrección.'
                USING ERRCODE = 'P0001';
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS usuario_datos_fijos_trg ON usuario;
CREATE TRIGGER usuario_datos_fijos_trg
    BEFORE UPDATE ON usuario
    FOR EACH ROW EXECUTE FUNCTION usuario_datos_fijos();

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
              AND p.proname IN ('tf_usuario_validar_cedula', 'tf_usuario_normalizar', 'tf_practica_validar',
                                'tf_practica_hay_cupo', 'tf_resolucion_requiere_memo', 'tf_documento_calcular',
                                'tf_practica_reubicar', 'tf_visita_validar', 'tf_practica_bitacora',
                                'tf_solicitud_resolver', 'usuario_datos_fijos')
        LOOP
            EXECUTE format('REVOKE ALL ON ROUTINE %s FROM %s', v_objeto, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

COMMIT;
