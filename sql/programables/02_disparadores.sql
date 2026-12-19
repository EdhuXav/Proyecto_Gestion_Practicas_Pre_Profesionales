-- =====================================================================
-- 02_disparadores.sql
-- 10 disparadores y sus funciones asociadas
-- Plataforma de asignación y evaluación de prácticas preprofesionales
-- Se ejecuta en PostgreSQL (editor SQL de Supabase) después de 00_datos_prueba.sql.
-- Orden de ejecución: 01, 02, 03, 04, 05 y luego 06_pruebas.sql.
-- =====================================================================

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
-- T03 | Disparador: trg_inscripcion_validar
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_inscripcion_validar()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_rol     TEXT;
    v_carrera INTEGER;
    v_conv    convocatoria%ROWTYPE;
    v_estado  TEXT;
BEGIN
    SELECT rol, carrera_id INTO v_rol, v_carrera FROM usuario WHERE id = NEW.estudiante_id;
    IF v_rol IS DISTINCT FROM 'estudiante' THEN
        RAISE EXCEPTION 'Solo un estudiante puede inscribirse.';
    END IF;

    SELECT * INTO v_conv FROM convocatoria WHERE id = NEW.convocatoria_id;
    v_estado := fn_estado_convocatoria(v_conv.apertura, v_conv.cierre);
    IF v_estado <> 'abierta' THEN
        RAISE EXCEPTION 'La convocatoria "%" no está abierta (estado: %).', v_conv.nombre, v_estado;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM convocatoria_carrera
                   WHERE convocatoria_id = NEW.convocatoria_id AND carrera_id = v_carrera) THEN
        RAISE EXCEPTION 'La carrera del estudiante no participa en la convocatoria "%".', v_conv.nombre;
    END IF;

    IF NOT fn_convenio_vigente(NEW.empresa_id) THEN
        RAISE EXCEPTION 'La empresa seleccionada no tiene convenio vigente.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM vacante
                   WHERE convocatoria_id = NEW.convocatoria_id
                     AND empresa_id = NEW.empresa_id AND cantidad > 0) THEN
        RAISE EXCEPTION 'La empresa seleccionada no ofrece vacantes en esta convocatoria.';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_inscripcion_validar ON inscripcion;
CREATE TRIGGER trg_inscripcion_validar
    BEFORE INSERT ON inscripcion
    FOR EACH ROW EXECUTE FUNCTION tf_inscripcion_validar();

-- ---------------------------------------------------------------------
-- T04 | Disparador: trg_asignacion_hay_vacante
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_asignacion_hay_vacante()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_convocatoria INTEGER;
BEGIN
    IF NEW.vigente THEN
        SELECT convocatoria_id INTO v_convocatoria FROM inscripcion WHERE id = NEW.inscripcion_id;
        IF fn_vacantes_disponibles(v_convocatoria, NEW.empresa_id) <= 0 THEN
            RAISE EXCEPTION 'La empresa % no tiene vacantes disponibles en esta convocatoria.', NEW.empresa_id;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_asignacion_hay_vacante ON asignacion;
CREATE TRIGGER trg_asignacion_hay_vacante
    BEFORE INSERT ON asignacion
    FOR EACH ROW EXECUTE FUNCTION tf_asignacion_hay_vacante();

-- ---------------------------------------------------------------------
-- T05 | Disparador: trg_asignacion_requiere_cumple
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_asignacion_requiere_cumple()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_cumple BOOLEAN;
BEGIN
    SELECT v.cumple INTO v_cumple
    FROM verificacion v
    WHERE v.inscripcion_id = NEW.inscripcion_id
    ORDER BY v.verificado_en DESC, v.id DESC
    LIMIT 1;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'La inscripción % no tiene verificación académica registrada.', NEW.inscripcion_id;
    ELSIF NOT v_cumple THEN
        RAISE EXCEPTION 'La inscripción % no cumple el mínimo de asignaturas aprobadas.', NEW.inscripcion_id;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_asignacion_requiere_cumple ON asignacion;
CREATE TRIGGER trg_asignacion_requiere_cumple
    BEFORE INSERT ON asignacion
    FOR EACH ROW EXECUTE FUNCTION tf_asignacion_requiere_cumple();

-- ---------------------------------------------------------------------
-- T06 | Disparador: trg_verificacion_calcular
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_verificacion_calcular()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_minimo INTEGER;
BEGIN
    SELECT c.min_asignaturas INTO v_minimo
    FROM inscripcion i
    JOIN usuario u ON u.id = i.estudiante_id
    JOIN carrera c ON c.id = u.carrera_id
    WHERE i.id = NEW.inscripcion_id;

    IF v_minimo IS NULL THEN
        RAISE EXCEPTION 'No se encontró la carrera del estudiante de la inscripción %.', NEW.inscripcion_id;
    END IF;
    NEW.minimo_requerido := v_minimo;
    NEW.cumple := NEW.asignaturas_aprobadas >= v_minimo;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_verificacion_calcular ON verificacion;
CREATE TRIGGER trg_verificacion_calcular
    BEFORE INSERT ON verificacion
    FOR EACH ROW EXECUTE FUNCTION tf_verificacion_calcular();

-- ---------------------------------------------------------------------
-- T07 | Disparador: trg_asignacion_reubicar
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_asignacion_reubicar()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.tipo = 'reubicacion' THEN
        UPDATE asignacion
           SET vigente = FALSE
         WHERE inscripcion_id = NEW.inscripcion_id
           AND vigente;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'La inscripción % no tiene una asignación vigente que reubicar.', NEW.inscripcion_id;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_asignacion_reubicar ON asignacion;
CREATE TRIGGER trg_asignacion_reubicar
    BEFORE INSERT ON asignacion
    FOR EACH ROW EXECUTE FUNCTION tf_asignacion_reubicar();

-- ---------------------------------------------------------------------
-- T08 | Disparador: trg_evaluacion_validar
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_evaluacion_validar()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_vigente BOOLEAN;
BEGIN
    SELECT vigente INTO v_vigente FROM asignacion WHERE id = NEW.asignacion_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La asignación % no existe.', NEW.asignacion_id;
    END IF;
    IF NOT v_vigente THEN
        RAISE EXCEPTION 'No se puede evaluar la asignación % porque ya no está vigente.', NEW.asignacion_id;
    END IF;
    IF NEW.fecha > current_date THEN
        RAISE EXCEPTION 'La fecha de la evaluación no puede ser futura.';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_evaluacion_validar ON evaluacion;
CREATE TRIGGER trg_evaluacion_validar
    BEFORE INSERT ON evaluacion
    FOR EACH ROW EXECUTE FUNCTION tf_evaluacion_validar();

-- ---------------------------------------------------------------------
-- T09 | Disparador: trg_asignacion_bitacora
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_asignacion_bitacora()
RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_accion TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_accion := CASE NEW.tipo WHEN 'reubicacion' THEN 'REUBICAR' ELSE 'ASIGNAR' END;
    ELSIF OLD.vigente AND NOT NEW.vigente THEN
        v_accion := 'ANULAR';
    ELSE
        v_accion := 'ACTUALIZAR';
    END IF;

    INSERT INTO bitacora (usuario_id, accion, entidad, entidad_id, detalle)
    VALUES (NEW.asignado_por, v_accion, 'asignacion', NEW.id,
            format('Inscripcion %s - empresa %s - tipo %s', NEW.inscripcion_id, NEW.empresa_id, NEW.tipo));
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_asignacion_bitacora ON asignacion;
CREATE TRIGGER trg_asignacion_bitacora
    AFTER INSERT OR UPDATE ON asignacion
    FOR EACH ROW EXECUTE FUNCTION tf_asignacion_bitacora();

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