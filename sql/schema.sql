-- =====================================================================
-- schema.sql
-- Tablas de SIGPP (PostgreSQL 14 o superior): 21 tablas del proceso de prácticas laborales.
-- Solo para una base nueva: no borra nada, y si las tablas ya existen se detiene sin
-- cambiar nada. Después, los archivos de sql/programables en este orden: 04, 01, 02, 03 y 05.
-- =====================================================================
BEGIN;

DO $$
BEGIN
    IF to_regclass('usuario') IS NOT NULL OR to_regclass('practica') IS NOT NULL THEN
        RAISE EXCEPTION 'Esta base ya tiene las tablas de SIGPP: schema.sql es solo para una base nueva.';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- Estructura institucional: facultades, carreras y sus requisitos
-- ---------------------------------------------------------------------
CREATE TABLE facultad (
    id          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre      VARCHAR(150) NOT NULL,
    creada_en   TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT facultad_nombre_vacio CHECK (length(btrim(nombre)) > 0)
);
CREATE UNIQUE INDEX facultad_nombre_uq ON facultad (lower(nombre));

CREATE TABLE carrera (
    id                 INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    facultad_id        INTEGER      NOT NULL REFERENCES facultad(id) ON DELETE RESTRICT,
    nombre             VARCHAR(150) NOT NULL,
    -- Dato del modelo anterior: el sistema ya no lo usa, pero la tabla lo exige.
    min_asignaturas    SMALLINT     NOT NULL CHECK (min_asignaturas > 0 AND min_asignaturas <= 200),
    creada_en          TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT carrera_nombre_vacio CHECK (length(btrim(nombre)) > 0)
);
CREATE UNIQUE INDEX carrera_facultad_nombre_uq ON carrera (facultad_id, lower(nombre));

CREATE TABLE requisito_carrera (
    carrera_id       INTEGER PRIMARY KEY REFERENCES carrera(id) ON DELETE CASCADE,
    siglas           VARCHAR(15)  NOT NULL DEFAULT '',
    semestre_minimo  SMALLINT     NOT NULL DEFAULT 7 CHECK (semestre_minimo BETWEEN 1 AND 12),
    asignatura       VARCHAR(120) NOT NULL DEFAULT 'Aplicaciones Distribuidas',
    horas_totales    SMALLINT     NOT NULL DEFAULT 240 CHECK (horas_totales BETWEEN 1 AND 2000)
);

-- ---------------------------------------------------------------------
-- Usuarios y sesiones. Los datos de registro no cambian: ver usuario_datos_fijos_trg
--   en 02_disparadores.sql
-- ---------------------------------------------------------------------
CREATE TABLE usuario (
    id             INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    cedula         CHAR(10)     NOT NULL CHECK (cedula ~ '^[0-9]{10}$'),
    nombres        VARCHAR(80)  NOT NULL,
    apellidos      VARCHAR(80)  NOT NULL,
    correo         VARCHAR(120) NOT NULL CHECK (correo ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
    password_hash  TEXT         NOT NULL,
    rol            VARCHAR(15)  NOT NULL CHECK (rol IN
                   ('estudiante', 'tutor_academico', 'tutor_laboral', 'coord_area', 'coordinador', 'administrador')),
    carrera_id     INTEGER REFERENCES carrera(id) ON DELETE RESTRICT,
    ciudad         VARCHAR(80),
    sector         VARCHAR(80),
    activo         BOOLEAN      NOT NULL DEFAULT TRUE,
    creado_en      TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT usuario_cedula_uq UNIQUE (cedula),
    -- Un estudiante siempre tiene carrera y localidad.
    CONSTRAINT usuario_estudiante_datos CHECK (
        rol <> 'estudiante' OR (carrera_id IS NOT NULL AND ciudad IS NOT NULL AND sector IS NOT NULL)
    )
);
CREATE UNIQUE INDEX usuario_correo_uq ON usuario (lower(correo));

CREATE TABLE sesion (
    token       CHAR(64)    PRIMARY KEY,
    usuario_id  INTEGER     NOT NULL REFERENCES usuario(id) ON DELETE CASCADE,
    creada_en   TIMESTAMPTZ NOT NULL DEFAULT now(),
    expira_en   TIMESTAMPTZ NOT NULL
);
CREATE INDEX sesion_usuario_idx ON sesion (usuario_id);

-- ---------------------------------------------------------------------
-- Períodos académicos: a lo sumo uno activo
-- ---------------------------------------------------------------------
CREATE TABLE periodo (
    id            INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre        VARCHAR(60) NOT NULL,
    fecha_inicio  DATE        NOT NULL,
    fecha_fin     DATE        NOT NULL,
    estado        VARCHAR(12) NOT NULL DEFAULT 'planificado'
                  CHECK (estado IN ('planificado', 'activo', 'cerrado')),
    creado_en     TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT periodo_fechas CHECK (fecha_fin > fecha_inicio),
    CONSTRAINT periodo_nombre_vacio CHECK (length(btrim(nombre)) > 0)
);
CREATE UNIQUE INDEX periodo_nombre_uq ON periodo (lower(nombre));
-- A lo sumo un período activo a la vez.
CREATE UNIQUE INDEX periodo_un_activo_uq ON periodo ((TRUE)) WHERE estado = 'activo';

-- ---------------------------------------------------------------------
-- Empresas, convenios y la empresa de cada tutor laboral
-- ---------------------------------------------------------------------
CREATE TABLE empresa (
    id                   INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nombre               VARCHAR(150) NOT NULL,
    ruc                  CHAR(13)     NOT NULL CHECK (ruc ~ '^[0-9]{13}$'),
    ciudad               VARCHAR(80)  NOT NULL,
    sector               VARCHAR(80)  NOT NULL,
    telefono             VARCHAR(20),
    correo_contacto      VARCHAR(120) CHECK (correo_contacto IS NULL
                                             OR correo_contacto ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
    responsable_laboral  VARCHAR(120) NOT NULL,
    creada_en            TIMESTAMPTZ  NOT NULL DEFAULT now(),
    direccion            VARCHAR(200),
    actividad            TEXT,
    -- Departamentos de la propia universidad: no necesitan convenio y comparten RUC.
    es_interna           BOOLEAN      NOT NULL DEFAULT FALSE,
    CONSTRAINT empresa_nombre_vacio CHECK (length(btrim(nombre)) > 0)
);
CREATE UNIQUE INDEX empresa_ruc_externa_uq ON empresa (ruc) WHERE NOT es_interna;

CREATE TABLE convenio (
    id            INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    empresa_id    INTEGER NOT NULL REFERENCES empresa(id) ON DELETE RESTRICT,
    fecha_inicio  DATE    NOT NULL,
    fecha_fin     DATE    NOT NULL,
    creado_en     TIMESTAMPTZ NOT NULL DEFAULT now(),
    tipo          VARCHAR(10) NOT NULL DEFAULT 'especifico' CHECK (tipo IN ('especifico', 'marco')),
    -- Cupos por período que define la empresa (NULL = sin límite).
    cupos         SMALLINT CHECK (cupos IS NULL OR cupos > 0),
    CONSTRAINT convenio_fechas CHECK (fecha_fin >= fecha_inicio)
);

CREATE TABLE tutor_empresa (
    usuario_id  INTEGER PRIMARY KEY REFERENCES usuario(id) ON DELETE CASCADE,
    empresa_id  INTEGER NOT NULL REFERENCES empresa(id) ON DELETE RESTRICT
);

-- ---------------------------------------------------------------------
-- Memos: uno para varios estudiantes
-- ---------------------------------------------------------------------
CREATE TABLE memo (
    id           INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    periodo_id   INTEGER      NOT NULL REFERENCES periodo(id) ON DELETE RESTRICT,
    tipo         VARCHAR(6)   NOT NULL CHECK (tipo IN ('inicio', 'fin')),
    numero       VARCHAR(60)  NOT NULL CHECK (length(btrim(numero)) > 0),
    fecha        DATE         NOT NULL,
    emitido_por  INTEGER      NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    creado_en    TIMESTAMPTZ  NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX memo_numero_uq ON memo (lower(numero));

-- ---------------------------------------------------------------------
-- Práctica: expediente de un estudiante en un período
-- ---------------------------------------------------------------------
CREATE TABLE practica (
    id                 INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    periodo_id         INTEGER      NOT NULL REFERENCES periodo(id) ON DELETE RESTRICT,
    carrera_id         INTEGER      NOT NULL REFERENCES carrera(id) ON DELETE RESTRICT,
    -- Datos del reporte de matriculados del SGA
    cedula             CHAR(10)     NOT NULL CHECK (cedula ~ '^[0-9]{10}$'),
    apellidos          VARCHAR(80)  NOT NULL,
    nombres            VARCHAR(80)  NOT NULL,
    correo             VARCHAR(120),
    semestre           SMALLINT     NOT NULL CHECK (semestre BETWEEN 1 AND 12),
    condicion          VARCHAR(12)  NOT NULL CHECK (condicion IN ('aprobada', 'matriculado')),
    estudiante_id      INTEGER REFERENCES usuario(id) ON DELETE RESTRICT,
    enviado_en         TIMESTAMPTZ,
    modalidad          VARCHAR(10)  NOT NULL DEFAULT 'empresa' CHECK (modalidad IN ('empresa', 'ayudantia')),
    estado             VARCHAR(12)  NOT NULL DEFAULT 'habilitado' CHECK (estado IN
                       ('habilitado', 'preferencia', 'asignado', 'docs_inicio', 'memo_inicio', 'en_practica',
                        'cierre', 'memo_fin', 'finalizado', 'ayudantia', 'retirado')),
    -- Preferencia del estudiante
    preferencia        VARCHAR(10) CHECK (preferencia IN ('convenio', 'nueva', 'tutora')),
    pref_empresa_id    INTEGER REFERENCES empresa(id) ON DELETE SET NULL,
    pref_detalle       TEXT,
    -- Lugar asignado por la tutora
    empresa_id         INTEGER REFERENCES empresa(id)  ON DELETE RESTRICT,
    convenio_id        INTEGER REFERENCES convenio(id) ON DELETE RESTRICT,
    tutor_laboral_id   INTEGER REFERENCES usuario(id)  ON DELETE RESTRICT,
    asignado_por       INTEGER REFERENCES usuario(id)  ON DELETE RESTRICT,
    asignado_en        TIMESTAMPTZ,
    dias_laborales     VARCHAR(7)   NOT NULL DEFAULT '12345' CHECK (dias_laborales ~ '^[1-7]{1,7}$'),
    horas_diarias      SMALLINT     NOT NULL DEFAULT 8 CHECK (horas_diarias BETWEEN 1 AND 8),
    hora_entrada       TIME         NOT NULL DEFAULT '08:00',
    fecha_inicio       DATE,
    fecha_fin          DATE,
    horas_totales      SMALLINT     NOT NULL DEFAULT 240 CHECK (horas_totales > 0),
    -- Horas contadas antes de una interrupción y fecha en que retoma
    horas_reconocidas  SMALLINT     NOT NULL DEFAULT 0 CHECK (horas_reconocidas >= 0),
    reanudacion        DATE,
    memo_inicio_id     INTEGER REFERENCES memo(id) ON DELETE RESTRICT,
    memo_fin_id        INTEGER REFERENCES memo(id) ON DELETE RESTRICT,
    motivo_retiro      TEXT,
    creado_por         INTEGER      NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    creado_en          TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT practica_periodo_cedula_uq UNIQUE (periodo_id, cedula),
    CONSTRAINT practica_fechas CHECK (fecha_fin IS NULL OR fecha_fin >= fecha_inicio),
    CONSTRAINT practica_con_lugar CHECK (
        modalidad = 'ayudantia'
        OR estado NOT IN ('asignado', 'docs_inicio', 'memo_inicio', 'en_practica', 'cierre', 'memo_fin', 'finalizado')
        OR (empresa_id IS NOT NULL AND tutor_laboral_id IS NOT NULL AND fecha_inicio IS NOT NULL))
);
CREATE INDEX practica_estudiante_idx ON practica (estudiante_id);
CREATE INDEX practica_tutor_laboral_idx ON practica (tutor_laboral_id);
CREATE INDEX practica_convenio_idx ON practica (convenio_id);

-- ---------------------------------------------------------------------
-- Planificación (Anexo 2), feriados, documentos y formatos
-- ---------------------------------------------------------------------
CREATE TABLE feriado (
    fecha   DATE PRIMARY KEY,
    nombre  VARCHAR(80) NOT NULL
);

CREATE TABLE actividad_plan (
    id           INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id  INTEGER  NOT NULL REFERENCES practica(id) ON DELETE CASCADE,
    fecha        DATE     NOT NULL,
    horas        SMALLINT NOT NULL CHECK (horas BETWEEN 1 AND 8),
    actividad    VARCHAR(300) NOT NULL DEFAULT '',
    CONSTRAINT actividad_plan_uq UNIQUE (practica_id, fecha)
);

CREATE TABLE documento (
    id              INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id     INTEGER      NOT NULL REFERENCES practica(id) ON DELETE CASCADE,
    tipo            VARCHAR(20)  NOT NULL CHECK (tipo IN
                    ('anexo1', 'anexo2', 'anexo3', 'solicitud', 'informe_mensual',
                     'documento_tecnico', 'informe_final', 'ayudantia')),
    numero          SMALLINT     NOT NULL DEFAULT 1 CHECK (numero > 0),
    horas           SMALLINT,
    nombre_archivo  VARCHAR(200) NOT NULL,
    contenido       BYTEA        NOT NULL,
    tamano_bytes    INTEGER      NOT NULL CHECK (tamano_bytes > 0 AND tamano_bytes <= 5242880),
    estado          VARCHAR(10)  NOT NULL DEFAULT 'pendiente' CHECK (estado IN ('pendiente', 'aprobado', 'rechazado')),
    observacion     TEXT,
    subido_en       TIMESTAMPTZ  NOT NULL DEFAULT now(),
    revisado_por    INTEGER REFERENCES usuario(id) ON DELETE RESTRICT,
    revisado_en     TIMESTAMPTZ
);
CREATE INDEX documento_practica_idx ON documento (practica_id, tipo, numero, id DESC);

CREATE TABLE formato (
    tipo             VARCHAR(20)  PRIMARY KEY,
    nombre_archivo   VARCHAR(200) NOT NULL,
    contenido        BYTEA        NOT NULL,
    actualizado_por  INTEGER      NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    actualizado_en   TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Resoluciones individuales, visitas e imprevistos
-- ---------------------------------------------------------------------
CREATE TABLE resolucion (
    id           INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id  INTEGER     NOT NULL REFERENCES practica(id) ON DELETE RESTRICT,
    tipo         VARCHAR(6)  NOT NULL CHECK (tipo IN ('inicio', 'fin')),
    numero       VARCHAR(60) NOT NULL CHECK (length(btrim(numero)) > 0),
    fecha        DATE        NOT NULL,
    emitida_por  INTEGER     NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    creada_en    TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT resolucion_una_por_tipo_uq UNIQUE (practica_id, tipo)
);
CREATE UNIQUE INDEX resolucion_numero_uq ON resolucion (lower(numero));

CREATE TABLE visita (
    id              INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id     INTEGER     NOT NULL REFERENCES practica(id) ON DELETE CASCADE,
    fecha           DATE        NOT NULL,
    cumple          BOOLEAN     NOT NULL,
    observaciones   TEXT        NOT NULL,
    registrada_por  INTEGER     NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    creada_en       TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE imprevisto (
    id                INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id       INTEGER     NOT NULL REFERENCES practica(id) ON DELETE CASCADE,
    fecha             DATE        NOT NULL,
    descripcion       TEXT        NOT NULL,
    estado            VARCHAR(10) NOT NULL DEFAULT 'reportado'
                      CHECK (estado IN ('reportado', 'confirmado', 'elevado', 'resuelto')),
    horas_cumplidas   SMALLINT CHECK (horas_cumplidas >= 0),
    nota_laboral      TEXT,
    nota_academica    TEXT,
    resultado         VARCHAR(10) CHECK (resultado IN ('continua', 'reconoce', 'retiro')),
    nota_coordinacion TEXT,
    creado_en         TIMESTAMPTZ NOT NULL DEFAULT now(),
    resuelto_en       TIMESTAMPTZ
);

-- ---------------------------------------------------------------------
-- Correcciones de datos, correos enviados y auditoría
-- ---------------------------------------------------------------------
CREATE TABLE solicitud_correccion (
    id               INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    estudiante_id    INTEGER NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    campo            VARCHAR(12) NOT NULL CHECK (campo IN ('cedula', 'nombres', 'apellidos', 'carrera')),
    valor_anterior   TEXT NOT NULL,
    valor_nuevo      TEXT NOT NULL,
    estado           VARCHAR(10) NOT NULL DEFAULT 'pendiente' CHECK (estado IN ('pendiente', 'aprobada', 'rechazada')),
    resuelta_por     INTEGER REFERENCES usuario(id),
    creada_en        TIMESTAMPTZ NOT NULL DEFAULT now(),
    resuelta_en      TIMESTAMPTZ,
    justificacion    TEXT,
    motivo_rechazo   TEXT
);

CREATE TABLE notificacion (
    id              INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    usuario_id      INTEGER NOT NULL REFERENCES usuario(id) ON DELETE CASCADE,
    correo          VARCHAR(120) NOT NULL,
    evento          VARCHAR(120) NOT NULL,
    asunto          VARCHAR(200) NOT NULL,
    cuerpo          TEXT NOT NULL,
    estado          VARCHAR(10) NOT NULL DEFAULT 'enviado' CHECK (estado IN ('enviado', 'fallido')),
    error           TEXT,
    reintentos      SMALLINT NOT NULL DEFAULT 0,
    periodo_id      INTEGER REFERENCES periodo(id) ON DELETE SET NULL,
    creada_en       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX notificacion_usuario_idx ON notificacion (usuario_id, creada_en DESC);

CREATE TABLE bitacora (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    usuario_id  INTEGER REFERENCES usuario(id) ON DELETE SET NULL,
    accion      VARCHAR(30) NOT NULL,
    entidad     VARCHAR(40) NOT NULL,
    entidad_id  INTEGER,
    detalle     TEXT,
    fecha       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX bitacora_fecha_idx ON bitacora (fecha DESC);

-- ---------------------------------------------------------------------
-- Seguridad: los datos no quedan expuestos por la API pública de Supabase. La aplicación
-- entra como propietaria de las tablas y no se ve afectada.
-- ---------------------------------------------------------------------
DO $$
DECLARE
    v_tabla TEXT;
    v_rol   TEXT;
BEGIN
    FOREACH v_tabla IN ARRAY ARRAY['requisito_carrera', 'tutor_empresa', 'memo', 'practica', 'feriado',
                                   'actividad_plan', 'documento', 'formato', 'resolucion', 'visita', 'imprevisto'] LOOP
        EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', v_tabla);
    END LOOP;
    FOR v_rol IN
        SELECT 'PUBLIC'
        UNION ALL
        SELECT quote_ident(rolname) FROM pg_roles WHERE rolname IN ('anon', 'authenticated')
    LOOP
        FOREACH v_tabla IN ARRAY ARRAY['facultad', 'carrera', 'requisito_carrera', 'usuario', 'sesion', 'periodo',
                                       'empresa', 'convenio', 'tutor_empresa', 'memo', 'practica', 'feriado',
                                       'actividad_plan', 'documento', 'formato', 'resolucion', 'visita', 'imprevisto',
                                       'solicitud_correccion', 'notificacion', 'bitacora'] LOOP
            EXECUTE format('REVOKE ALL ON %I FROM %s', v_tabla, v_rol);
        END LOOP;
    END LOOP;
END;
$$;

-- Feriados nacionales en su fecha original. Revisa los traslados oficiales de cada
-- año en el módulo "Formatos y feriados".
INSERT INTO feriado (fecha, nombre) VALUES
    ('2026-11-02', 'Día de los Difuntos'), ('2026-11-03', 'Independencia de Cuenca'), ('2026-12-25', 'Navidad'),
    ('2027-01-01', 'Año Nuevo'), ('2027-02-08', 'Carnaval'), ('2027-02-09', 'Carnaval'), ('2027-03-26', 'Viernes Santo'),
    ('2027-05-01', 'Día del Trabajo'), ('2027-05-24', 'Batalla de Pichincha'), ('2027-08-10', 'Primer Grito de Independencia'),
    ('2027-10-09', 'Independencia de Guayaquil'), ('2027-11-02', 'Día de los Difuntos'),
    ('2027-11-03', 'Independencia de Cuenca'), ('2027-12-25', 'Navidad')
ON CONFLICT (fecha) DO NOTHING;

COMMIT;
