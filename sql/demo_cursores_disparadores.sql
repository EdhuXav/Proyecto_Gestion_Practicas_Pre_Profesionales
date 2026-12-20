-- =====================================================================
-- demo_cursores_disparadores.sql
-- Demostración de los 10 cursores y los 10 disparadores para la presentación.
--
-- PARTE 1: los 10 cursores con los datos reales. Selecciona una consulta y
--          ejecútala sola para ver su tabla de resultados.
-- PARTE 2: los 10 cursores y los 10 disparadores con datos de demostración.
--          Ejecútala completa, desde su BEGIN hasta su ROLLBACK: crea sus
--          propios datos, hace las pruebas, muestra una tabla con todos los
--          resultados y lo deshace todo. No deja nada guardado.
--
-- Requiere sql/schema.sql y los cinco archivos de sql/programables.
-- =====================================================================

-- =====================================================================
-- PARTE 1 | Cursores con los datos reales (período más reciente)
-- =====================================================================

-- C01 | A quién asignar en la primera empresa, según los cupos de su convenio
SELECT * FROM cur_sugerir_asignaciones((SELECT id FROM periodo ORDER BY fecha_inicio DESC LIMIT 1),
                                       (SELECT id FROM empresa WHERE NOT es_interna ORDER BY id LIMIT 1));

-- C02 | Documentos que esperan revisión y su prioridad
SELECT * FROM cur_documentos_sin_revisar((SELECT id FROM periodo ORDER BY fecha_inicio DESC LIMIT 1));

-- C03 | Una empresa con cupo para cada estudiante que espera lugar
SELECT * FROM cur_proponer_lugares((SELECT id FROM periodo ORDER BY fecha_inicio DESC LIMIT 1));

-- C04 | Convenios vencidos o que vencen en los próximos 60 días
SELECT * FROM cur_convenios_por_vencer(60);

-- C05 | Estudiantes por carrera, con acumulado y total
SELECT * FROM cur_resumen_periodo((SELECT id FROM periodo ORDER BY fecha_inicio DESC LIMIT 1));

-- C06 | A quién recordar y qué le falta
SELECT * FROM cur_recordatorio_estudiantes((SELECT id FROM periodo ORDER BY fecha_inicio DESC LIMIT 1));

-- C07 | Empresas según el cumplimiento visto en las visitas
SELECT * FROM cur_ranking_empresas_visitas();

-- C08 | Qué responder a cada solicitud de corrección pendiente
SELECT * FROM cur_revisar_solicitudes();

-- C09 | Empresas de una ciudad y sus cupos libres
SELECT * FROM cur_empresas_de_ciudad('Quevedo', (SELECT id FROM periodo ORDER BY fecha_inicio DESC LIMIT 1));

-- C10 | Cuántas sesiones vencidas se borrarían (ejecuta las tres líneas juntas: se deshace)
BEGIN;
SELECT cur_depurar_sesiones() AS sesiones_vencidas_borradas;
ROLLBACK;


-- =====================================================================
-- PARTE 2 | Demostración completa con datos propios. Ejecutar desde aquí
--           hasta el ROLLBACK final.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- Ayudas temporales: desaparecen con el ROLLBACK
-- ---------------------------------------------------------------------
CREATE TEMP TABLE demo_resultado (
    orden     INTEGER GENERATED ALWAYS AS IDENTITY,
    objeto    TEXT,
    caso      TEXT,
    esperado  TEXT,
    resultado TEXT,
    correcto  TEXT
);

CREATE FUNCTION pg_temp.hoy() RETURNS DATE LANGUAGE sql STABLE AS
$$ SELECT (now() AT TIME ZONE 'America/Guayaquil')::DATE $$;
CREATE FUNCTION pg_temp.per() RETURNS INTEGER LANGUAGE sql STABLE AS
$$ SELECT id FROM periodo WHERE nombre = 'DEMO abierto' $$;
CREATE FUNCTION pg_temp.emp(p_nombre TEXT) RETURNS INTEGER LANGUAGE sql STABLE AS
$$ SELECT id FROM empresa WHERE nombre = p_nombre $$;
CREATE FUNCTION pg_temp.conv(p_empresa TEXT) RETURNS INTEGER LANGUAGE sql STABLE AS
$$ SELECT c.id FROM convenio c JOIN empresa e ON e.id = c.empresa_id WHERE e.nombre = p_empresa $$;
CREATE FUNCTION pg_temp.usu(p_nombre TEXT) RETURNS INTEGER LANGUAGE sql STABLE AS
$$ SELECT id FROM usuario WHERE apellidos = 'Demo' AND nombres = p_nombre $$;
CREATE FUNCTION pg_temp.prac(p_nombre TEXT) RETURNS INTEGER LANGUAGE sql STABLE AS
$$ SELECT id FROM practica WHERE apellidos = 'Demo' AND nombres = p_nombre $$;

-- Ejecuta una sentencia y anota si fue aceptada o rechazada. p_consulta muestra su efecto y
-- p_espera es el texto que debe aparecer en el resultado.
CREATE FUNCTION pg_temp.probar(p_objeto TEXT, p_caso TEXT, p_debe TEXT, p_sentencia TEXT, p_espera TEXT,
                               p_consulta TEXT DEFAULT NULL)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
    v_bien   BOOLEAN;
    v_texto  TEXT;
    v_efecto TEXT;
BEGIN
    BEGIN
        EXECUTE p_sentencia;
        v_bien := p_debe = 'PASA';
        v_texto := 'ACEPTADO';
    EXCEPTION WHEN OTHERS THEN
        v_bien := p_debe = 'FALLA';
        v_texto := 'RECHAZADO: ' || SQLERRM;
    END;
    IF p_consulta IS NOT NULL THEN
        EXECUTE p_consulta INTO v_efecto;
        v_texto := v_texto || ' | ' || coalesce(v_efecto, '(nada)');
    END IF;
    INSERT INTO demo_resultado (objeto, caso, esperado, resultado, correcto)
    VALUES (p_objeto, p_caso, p_debe, v_texto, CASE WHEN v_bien AND strpos(v_texto, p_espera) > 0 THEN 'SI' ELSE 'NO' END);
END;
$$;

-- Ejecuta la consulta de un cursor y anota cada fila. p_espera debe aparecer en alguna.
CREATE FUNCTION pg_temp.mostrar(p_objeto TEXT, p_caso TEXT, p_consulta TEXT, p_espera TEXT)
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
    v_filas TEXT[];
BEGIN
    EXECUTE format('SELECT array_agg(row_to_json(t)::TEXT) FROM (%s) t', p_consulta) INTO v_filas;
    INSERT INTO demo_resultado (objeto, caso, esperado, resultado, correcto)
    SELECT p_objeto, p_caso, 'FILAS', f,
           CASE WHEN strpos(array_to_string(v_filas, ' '), p_espera) > 0 THEN 'SI' ELSE 'NO' END
    FROM unnest(coalesce(v_filas, ARRAY['(sin filas)'])) AS f;
END;
$$;

-- ---------------------------------------------------------------------
-- Datos de demostración
-- ---------------------------------------------------------------------
INSERT INTO facultad (nombre) VALUES ('DEMO Facultad');
INSERT INTO carrera (facultad_id, nombre, min_asignaturas)
SELECT id, 'DEMO Carrera', 1 FROM facultad WHERE nombre = 'DEMO Facultad';
INSERT INTO requisito_carrera (carrera_id, semestre_minimo)
SELECT id, 7 FROM carrera WHERE nombre = 'DEMO Carrera';
INSERT INTO periodo (nombre, fecha_inicio, fecha_fin, estado) VALUES
    ('DEMO abierto', pg_temp.hoy() - 60, pg_temp.hoy() + 120, 'planificado'),
    ('DEMO cerrado', pg_temp.hoy() - 300, pg_temp.hoy() - 200, 'cerrado');

INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol, carrera_id, ciudad, sector)
SELECT v.cedula, v.nombres, 'Demo', lower(v.nombres) || '@demo.example', 'x', v.rol,
       CASE WHEN v.rol = 'estudiante' THEN c.id END, 'Ciudad Demo', 'Centro'
FROM carrera c CROSS JOIN (VALUES
    ('1259990016', 'Carla', 'coordinador'), ('1259990024', 'Teresa', 'tutor_academico'), ('1259990032', 'Luis', 'tutor_laboral'),
    ('1259990057', 'Ana', 'estudiante'), ('1259990065', 'Bruno', 'estudiante'), ('1259990073', 'Celia', 'estudiante'),
    ('1259990081', 'Dario', 'estudiante'), ('1259990099', 'Elena', 'estudiante'), ('1259990107', 'Fabio', 'estudiante'),
    ('1259990115', 'Gina', 'estudiante')) AS v (cedula, nombres, rol)
WHERE c.nombre = 'DEMO Carrera';

-- Alfa tiene 2 cupos y Beta 1; el convenio de Beta vence en 5 días.
INSERT INTO empresa (nombre, ruc, ciudad, sector, responsable_laboral) VALUES
    ('DEMO Alfa', '9999999990001', 'Ciudad Demo', 'Centro', 'Responsable'),
    ('DEMO Beta', '9999999991001', 'Otra Ciudad', 'Centro', 'Responsable');
INSERT INTO convenio (empresa_id, fecha_inicio, fecha_fin, cupos) VALUES
    (pg_temp.emp('DEMO Alfa'), pg_temp.hoy() - 60, pg_temp.hoy() + 100, 2),
    (pg_temp.emp('DEMO Beta'), pg_temp.hoy() - 60, pg_temp.hoy() + 5, 1);

-- Ana ya está en prácticas; Bruno, Celia y Dario eligieron Alfa; Elena no ha elegido y Fabio
-- espera su resolución de inicio en Beta.
INSERT INTO memo (periodo_id, tipo, numero, fecha, emitido_por) VALUES
    (pg_temp.per(), 'inicio', 'DEMO-MEMO-1', pg_temp.hoy(), pg_temp.usu('Teresa'));
INSERT INTO practica (periodo_id, carrera_id, cedula, apellidos, nombres, semestre, condicion, estudiante_id, enviado_en,
                      estado, preferencia, pref_empresa_id, empresa_id, convenio_id, tutor_laboral_id, asignado_por,
                      asignado_en, fecha_inicio, memo_inicio_id, creado_por)
SELECT pg_temp.per(), u.carrera_id, u.cedula, u.apellidos, u.nombres, 7, 'aprobada', u.id, now(), v.estado,
       CASE WHEN v.elige IS NOT NULL THEN 'convenio' END, pg_temp.emp(v.elige), pg_temp.emp(v.lugar), pg_temp.conv(v.lugar),
       CASE WHEN v.lugar IS NOT NULL THEN pg_temp.usu('Luis') END,
       CASE WHEN v.lugar IS NOT NULL THEN pg_temp.usu('Teresa') END,
       CASE WHEN v.lugar IS NOT NULL THEN now() - INTERVAL '20 days' END,
       CASE WHEN v.lugar IS NOT NULL THEN pg_temp.hoy() - 20 END,
       CASE WHEN v.estado = 'memo_inicio' THEN (SELECT id FROM memo WHERE numero = 'DEMO-MEMO-1') END, pg_temp.usu('Carla')
FROM (VALUES (1, 'Ana',   'en_practica', 'DEMO Alfa', 'DEMO Alfa'),
             (2, 'Bruno', 'preferencia', 'DEMO Alfa', NULL),
             (3, 'Celia', 'preferencia', 'DEMO Alfa', NULL),
             (4, 'Dario', 'preferencia', 'DEMO Alfa', NULL),
             (5, 'Elena', 'habilitado',  NULL,        NULL),
             (6, 'Fabio', 'memo_inicio', 'DEMO Beta', 'DEMO Beta')) AS v (n, nombre, estado, elige, lugar)
JOIN usuario u ON u.id = pg_temp.usu(v.nombre)
ORDER BY v.n;
-- Celia ya no llega al semestre mínimo: el cursor C01 debe avisarlo.
UPDATE practica SET semestre = 6 WHERE id = pg_temp.prac('Celia');

INSERT INTO documento (practica_id, tipo, numero, nombre_archivo, contenido, tamano_bytes, estado, subido_en) VALUES
    (pg_temp.prac('Ana'), 'informe_mensual', 1, 'informe.pdf', '%PDF-1.4', 8, 'pendiente', now() - INTERVAL '6 days'),
    (pg_temp.prac('Ana'), 'documento_tecnico', 1, 'tecnico.pdf', '%PDF-1.4', 8, 'rechazado', now() - INTERVAL '1 day');
INSERT INTO visita (practica_id, fecha, cumple, observaciones, registrada_por) VALUES
    (pg_temp.prac('Ana'), pg_temp.hoy() - 10, TRUE, 'Cumple', pg_temp.usu('Teresa')),
    (pg_temp.prac('Ana'), pg_temp.hoy() - 5, FALSE, 'No asistió', pg_temp.usu('Teresa'));
INSERT INTO solicitud_correccion (estudiante_id, campo, valor_anterior, valor_nuevo) VALUES
    (pg_temp.usu('Ana'), 'nombres', 'Ana', 'Anabel'), (pg_temp.usu('Bruno'), 'cedula', '1259990065', '1234567890');
INSERT INTO sesion (token, usuario_id, expira_en) VALUES (repeat('d', 64), pg_temp.usu('Ana'), now() - INTERVAL '1 hour');

-- ---------------------------------------------------------------------
-- CURSORES
-- ---------------------------------------------------------------------
SELECT pg_temp.mostrar('C01 cur_sugerir_asignaciones', 'Alfa tiene 2 cupos y Ana ya ocupa uno',
    $q$SELECT * FROM cur_sugerir_asignaciones(pg_temp.per(), pg_temp.emp('DEMO Alfa'))$q$, 'LISTA DE ESPERA');

SELECT pg_temp.mostrar('C02 cur_documentos_sin_revisar', 'Un informe espera hace 6 días',
    $q$SELECT * FROM cur_documentos_sin_revisar(pg_temp.per())$q$, 'URGENTE');

SELECT pg_temp.mostrar('C03 cur_proponer_lugares', 'Un solo cupo en su ciudad para cuatro estudiantes',
    $q$SELECT * FROM cur_proponer_lugares(pg_temp.per())$q$, 'misma ciudad');

SELECT pg_temp.mostrar('C04 cur_convenios_por_vencer', 'El convenio de Beta vence en 5 días',
    $q$SELECT * FROM cur_convenios_por_vencer(30) WHERE nombre_empresa LIKE 'DEMO%'$q$, 'CRITICO');

SELECT pg_temp.mostrar('C05 cur_resumen_periodo', 'Por carrera y total del período',
    $q$SELECT * FROM cur_resumen_periodo(pg_temp.per())$q$, 'TOTAL DEL PERIODO');

SELECT pg_temp.mostrar('C06 cur_recordatorio_estudiantes', 'Elena no ha elegido; Ana debe corregir un documento',
    $q$SELECT * FROM cur_recordatorio_estudiantes(pg_temp.per())$q$, 'corregir Documento técnico');

SELECT pg_temp.mostrar('C07 cur_ranking_empresas_visitas', 'En Alfa se cumplía en 1 de 2 visitas',
    $q$SELECT * FROM cur_ranking_empresas_visitas() WHERE nombre_empresa LIKE 'DEMO%'$q$, 'REGULAR');

SELECT pg_temp.mostrar('C08 cur_revisar_solicitudes', 'Un nombre correcto y una cédula inválida',
    $q$SELECT * FROM cur_revisar_solicitudes() WHERE nombre_estudiante LIKE 'Demo %'$q$, 'APROBABLE');

SELECT pg_temp.mostrar('C09 cur_empresas_de_ciudad', 'Empresas de Ciudad Demo con cupos libres',
    $q$SELECT * FROM cur_empresas_de_ciudad('ciudad demo', pg_temp.per())$q$, '"cupos_libres":1');

SELECT pg_temp.mostrar('C10 cur_depurar_sesiones', 'Borra las sesiones vencidas (se deshace al final)',
    $q$SELECT cur_depurar_sesiones() AS sesiones_borradas$q$, 'sesiones_borradas');

-- ---------------------------------------------------------------------
-- DISPARADORES: un caso que pasa y otro que falla para cada uno.
-- T02, T06, T07 y T09 transforman o registran, no rechazan por sí mismos:
-- su caso que falla muestra cómo protegen junto con las reglas de las tablas.
-- ---------------------------------------------------------------------

-- T01 | La cédula del estudiante debe ser válida
SELECT pg_temp.probar('T01 trg_usuario_validar_cedula', 'Cédula válida', 'PASA',
    $q$INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol, carrera_id, ciudad, sector)
       SELECT '1259990123', 'Hugo', 'Demo', 'hugo@demo.example', 'x', 'estudiante', id, 'Ciudad Demo', 'Centro'
       FROM carrera WHERE nombre = 'DEMO Carrera'$q$, 'ACEPTADO');
SELECT pg_temp.probar('T01 trg_usuario_validar_cedula', 'Dígito verificador incorrecto', 'FALLA',
    $q$INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol, carrera_id, ciudad, sector)
       SELECT '1234567890', 'Ines', 'Demo', 'ines@demo.example', 'x', 'estudiante', id, 'Ciudad Demo', 'Centro'
       FROM carrera WHERE nombre = 'DEMO Carrera'$q$, 'no es válida');

-- T02 | Normaliza el nombre y el correo
SELECT pg_temp.probar('T02 trg_usuario_normalizar', 'Ordena espacios y mayúsculas', 'PASA',
    $q$INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol, ciudad, sector)
       VALUES ('1259990131', '  jUAN   carlos ', 'demo', '  JUAN@DEMO.EXAMPLE ', 'x', 'tutor_laboral', 'Ciudad Demo', 'Centro')$q$,
    'Juan Carlos Demo <juan@demo.example>',
    $q$SELECT format('%s %s <%s>', nombres, apellidos, correo) FROM usuario WHERE cedula = '1259990131'$q$);
SELECT pg_temp.probar('T02 trg_usuario_normalizar', 'Un correo repetido no pasa aunque lleve espacios y mayúsculas', 'FALLA',
    $q$INSERT INTO usuario (cedula, nombres, apellidos, correo, password_hash, rol, ciudad, sector)
       VALUES ('1259990149', 'Otra', 'Demo', '  ANA@Demo.Example ', 'x', 'tutor_laboral', 'Ciudad Demo', 'Centro')$q$,
    'usuario_correo_uq');

-- T03 | Solo se habilita en un período abierto y con el semestre mínimo
SELECT pg_temp.probar('T03 trg_practica_validar', 'Séptimo semestre, período abierto', 'PASA',
    $q$INSERT INTO practica (periodo_id, carrera_id, cedula, apellidos, nombres, semestre, condicion, estudiante_id, creado_por)
       SELECT pg_temp.per(), carrera_id, cedula, 'Demo', 'Gina', 7, 'aprobada', id, pg_temp.usu('Carla')
       FROM usuario WHERE id = pg_temp.usu('Gina')$q$, 'ACEPTADO');
SELECT pg_temp.probar('T03 trg_practica_validar', 'Quinto semestre', 'FALLA',
    $q$INSERT INTO practica (periodo_id, carrera_id, cedula, apellidos, nombres, semestre, condicion, estudiante_id, creado_por)
       SELECT pg_temp.per(), carrera_id, cedula, 'Demo', 'Hugo', 5, 'aprobada', id, pg_temp.usu('Carla')
       FROM usuario WHERE id = pg_temp.usu('Hugo')$q$, 'al menos en semestre 7');
SELECT pg_temp.probar('T03 trg_practica_validar', 'Período cerrado', 'FALLA',
    $q$INSERT INTO practica (periodo_id, carrera_id, cedula, apellidos, nombres, semestre, condicion, estudiante_id, creado_por)
       SELECT (SELECT id FROM periodo WHERE nombre = 'DEMO cerrado'), carrera_id, cedula, 'Demo', 'Hugo', 7, 'aprobada', id,
              pg_temp.usu('Carla')
       FROM usuario WHERE id = pg_temp.usu('Hugo')$q$, 'ya terminó');

-- T04 | El convenio debe tener cupo
SELECT pg_temp.probar('T04 trg_practica_hay_cupo', 'Bruno ocupa el segundo cupo de Alfa', 'PASA',
    $q$UPDATE practica
          SET empresa_id = pg_temp.emp('DEMO Alfa'), convenio_id = pg_temp.conv('DEMO Alfa'),
              tutor_laboral_id = pg_temp.usu('Luis'), asignado_en = clock_timestamp(),
              fecha_inicio = pg_temp.hoy(), estado = 'asignado'
        WHERE id = pg_temp.prac('Bruno')$q$, 'ACEPTADO');
SELECT pg_temp.probar('T04 trg_practica_hay_cupo', 'Dario ya no tiene cupo en Alfa', 'FALLA',
    $q$UPDATE practica
          SET empresa_id = pg_temp.emp('DEMO Alfa'), convenio_id = pg_temp.conv('DEMO Alfa'),
              tutor_laboral_id = pg_temp.usu('Luis'), asignado_en = clock_timestamp(),
              fecha_inicio = pg_temp.hoy(), estado = 'asignado'
        WHERE id = pg_temp.prac('Dario')$q$, 'todos sus cupos ocupados');

-- T05 | La resolución necesita su memo
SELECT pg_temp.probar('T05 trg_resolucion_requiere_memo', 'Fabio tiene memo y espera la resolución de inicio', 'PASA',
    $q$INSERT INTO resolucion (practica_id, tipo, numero, fecha, emitida_por)
       VALUES (pg_temp.prac('Fabio'), 'inicio', 'DEMO-RES-1', pg_temp.hoy(), pg_temp.usu('Carla'))$q$, 'ACEPTADO');
SELECT pg_temp.probar('T05 trg_resolucion_requiere_memo', 'Bruno aún no tiene memo', 'FALLA',
    $q$INSERT INTO resolucion (practica_id, tipo, numero, fecha, emitida_por)
       VALUES (pg_temp.prac('Bruno'), 'inicio', 'DEMO-RES-2', pg_temp.hoy(), pg_temp.usu('Carla'))$q$,
    'no espera una resolución');

-- T06 | El tamaño se calcula del archivo, no de lo que diga quien lo sube
SELECT pg_temp.probar('T06 trg_documento_calcular', 'Se declara 1 byte y 99 horas; el archivo tiene 8 bytes', 'PASA',
    $q$INSERT INTO documento (practica_id, tipo, horas, nombre_archivo, contenido, tamano_bytes, estado)
       VALUES (pg_temp.prac('Bruno'), 'anexo1', 99, 'anexo1.pdf', '%PDF-1.4', 1, 'aprobado')$q$,
    '8 bytes, horas: ninguna',
    $q$SELECT format('%s bytes, horas: %s', tamano_bytes, coalesce(horas::TEXT, 'ninguna'))
       FROM documento WHERE practica_id = pg_temp.prac('Bruno')$q$);
SELECT pg_temp.probar('T06 trg_documento_calcular', 'Un archivo de más de 5 MB declarado como 1 byte', 'FALLA',
    $q$INSERT INTO documento (practica_id, tipo, nombre_archivo, contenido, tamano_bytes)
       VALUES (pg_temp.prac('Bruno'), 'anexo2', 'grande.pdf', convert_to(repeat('x', 5242881), 'UTF8'), 1)$q$,
    'tamano_bytes');

-- T07 | Reasignar devuelve los documentos ya entregados
SELECT pg_temp.probar('T07 trg_practica_reubicar', 'Sin cupo en Beta: se rechaza y el documento sigue aprobado', 'FALLA',
    $q$UPDATE practica
          SET empresa_id = pg_temp.emp('DEMO Beta'), convenio_id = pg_temp.conv('DEMO Beta'), asignado_en = clock_timestamp()
        WHERE id = pg_temp.prac('Bruno')$q$, 'anexo1 aprobado',
    $q$SELECT tipo || ' ' || estado FROM documento WHERE practica_id = pg_temp.prac('Bruno')$q$);
SELECT pg_temp.probar('T07 trg_practica_reubicar', 'Nueva asignación con otro horario: el documento se devuelve', 'PASA',
    $q$UPDATE practica SET hora_entrada = '10:00', asignado_en = clock_timestamp()
        WHERE id = pg_temp.prac('Bruno')$q$, 'anexo1 rechazado',
    $q$SELECT tipo || ' ' || estado || ': ' || observacion FROM documento WHERE practica_id = pg_temp.prac('Bruno')$q$);

-- T08 | Solo se visita una práctica en curso, entre su inicio y hoy
SELECT pg_temp.probar('T08 trg_visita_validar', 'Visita de hoy a Ana', 'PASA',
    $q$INSERT INTO visita (practica_id, fecha, cumple, observaciones, registrada_por)
       VALUES (pg_temp.prac('Ana'), pg_temp.hoy(), TRUE, 'Cumple', pg_temp.usu('Teresa'))$q$, 'ACEPTADO');
SELECT pg_temp.probar('T08 trg_visita_validar', 'Visita con fecha de mañana', 'FALLA',
    $q$INSERT INTO visita (practica_id, fecha, cumple, observaciones, registrada_por)
       VALUES (pg_temp.prac('Ana'), pg_temp.hoy() + 1, TRUE, 'Cumple', pg_temp.usu('Teresa'))$q$,
    'entre el inicio de las prácticas y hoy');

-- T09 | Cada cambio de estado queda en la Auditoría del sistema
SELECT pg_temp.probar('T09 trg_practica_bitacora', 'Elena pasa a preferencia', 'PASA',
    $q$UPDATE practica SET estado = 'preferencia' WHERE id = pg_temp.prac('Elena')$q$, 'habilitado → preferencia',
    $q$SELECT string_agg(accion || ': ' || detalle, '; ') FROM bitacora
        WHERE entidad = 'practica' AND entidad_id = pg_temp.prac('Elena')$q$);
SELECT pg_temp.probar('T09 trg_practica_bitacora', 'Estado que no existe: se rechaza y no queda registro', 'FALLA',
    $q$UPDATE practica SET estado = 'inventado' WHERE id = pg_temp.prac('Dario')$q$, '| 0 registros',
    $q$SELECT count(*) || ' registros' FROM bitacora
        WHERE entidad = 'practica' AND entidad_id = pg_temp.prac('Dario')$q$);

-- T10 | Solo un coordinador resuelve las correcciones, y al aprobar se corrige el dato
SELECT pg_temp.probar('T10 trg_solicitud_resolver', 'Quien intenta aprobarla no es coordinador', 'FALLA',
    $q$UPDATE solicitud_correccion SET estado = 'aprobada', resuelta_por = pg_temp.usu('Teresa')
        WHERE valor_nuevo = 'Anabel' AND estudiante_id = pg_temp.usu('Ana')$q$, 'Solo un coordinador');
SELECT pg_temp.probar('T10 trg_solicitud_resolver', 'La coordinación la aprueba y el nombre se corrige', 'PASA',
    $q$UPDATE solicitud_correccion SET estado = 'aprobada', resuelta_por = pg_temp.usu('Carla')
        WHERE valor_nuevo = 'Anabel' AND estudiante_id = pg_temp.usu('Ana')$q$, 'nombre en la cuenta: Anabel',
    $q$SELECT 'nombre en la cuenta: ' || nombres FROM usuario WHERE cedula = '1259990057'$q$);

-- ---------------------------------------------------------------------
-- RESULTADOS: todo debe decir SI en la columna "correcto"
-- ---------------------------------------------------------------------
SELECT orden, objeto, caso, esperado, resultado, correcto FROM demo_resultado ORDER BY orden;

ROLLBACK;
