-- =====================================================================
-- 08_flujo_practicas_laborales.sql
-- Flujo real de prácticas laborales (entrevista a la coordinación):
--   listado del SGA -> lugar con convenio -> anexos -> memo y resolución de
--   inicio -> informes, visitas e imprevistos -> cierre -> memo y resolución
--   de fin.
-- Es repetible y solo AGREGA: no borra tablas ni registros existentes.
-- Ejecutar en el editor SQL de Supabase después de 07_modulos_faltantes.sql.
-- =====================================================================
BEGIN;

-- ---------------------------------------------------------------------
-- Roles nuevos: tutor académico (tutora de la carrera) y tutor laboral
-- ---------------------------------------------------------------------
ALTER TABLE usuario DROP CONSTRAINT IF EXISTS usuario_rol_check;
ALTER TABLE usuario ADD CONSTRAINT usuario_rol_check CHECK (rol IN
    ('estudiante', 'tutor_academico', 'tutor_laboral', 'coord_area', 'coordinador', 'administrador'));

-- ---------------------------------------------------------------------
-- Requisitos por carrera (permite llevar el sistema a otras carreras)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS requisito_carrera (
    carrera_id       INTEGER PRIMARY KEY REFERENCES carrera(id) ON DELETE CASCADE,
    siglas           VARCHAR(15)  NOT NULL DEFAULT '',
    semestre_minimo  SMALLINT     NOT NULL DEFAULT 7 CHECK (semestre_minimo BETWEEN 1 AND 12),
    asignatura       VARCHAR(120) NOT NULL DEFAULT 'Aplicaciones Distribuidas',
    horas_totales    SMALLINT     NOT NULL DEFAULT 240 CHECK (horas_totales BETWEEN 1 AND 2000)
);

-- ---------------------------------------------------------------------
-- Empresas y convenios: dirección, actividad, tipo y cupos
-- ---------------------------------------------------------------------
ALTER TABLE empresa ADD COLUMN IF NOT EXISTS direccion  VARCHAR(200);
ALTER TABLE empresa ADD COLUMN IF NOT EXISTS actividad  TEXT;
-- Departamentos de la propia universidad: no necesitan convenio y comparten RUC.
ALTER TABLE empresa ADD COLUMN IF NOT EXISTS es_interna BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE empresa DROP CONSTRAINT IF EXISTS empresa_ruc_uq;
CREATE UNIQUE INDEX IF NOT EXISTS empresa_ruc_externa_uq ON empresa (ruc) WHERE NOT es_interna;

ALTER TABLE convenio ADD COLUMN IF NOT EXISTS tipo VARCHAR(10) NOT NULL DEFAULT 'especifico';
ALTER TABLE convenio DROP CONSTRAINT IF EXISTS convenio_tipo_check;
ALTER TABLE convenio ADD CONSTRAINT convenio_tipo_check CHECK (tipo IN ('especifico', 'marco'));
-- Cupos por período que define la empresa (NULL = sin límite).
ALTER TABLE convenio ADD COLUMN IF NOT EXISTS cupos SMALLINT;
ALTER TABLE convenio DROP CONSTRAINT IF EXISTS convenio_cupos_check;
ALTER TABLE convenio ADD CONSTRAINT convenio_cupos_check CHECK (cupos IS NULL OR cupos > 0);

-- Empresa a la que pertenece cada tutor laboral.
CREATE TABLE IF NOT EXISTS tutor_empresa (
    usuario_id  INTEGER PRIMARY KEY REFERENCES usuario(id) ON DELETE CASCADE,
    empresa_id  INTEGER NOT NULL REFERENCES empresa(id) ON DELETE RESTRICT
);

-- ---------------------------------------------------------------------
-- Memos (uno para varios estudiantes)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS memo (
    id           INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    periodo_id   INTEGER      NOT NULL REFERENCES periodo(id) ON DELETE RESTRICT,
    tipo         VARCHAR(6)   NOT NULL CHECK (tipo IN ('inicio', 'fin')),
    numero       VARCHAR(60)  NOT NULL CHECK (length(btrim(numero)) > 0),
    fecha        DATE         NOT NULL,
    emitido_por  INTEGER      NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    creado_en    TIMESTAMPTZ  NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS memo_numero_uq ON memo (lower(numero));

-- ---------------------------------------------------------------------
-- Práctica: expediente de un estudiante en un período
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS practica (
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
CREATE INDEX IF NOT EXISTS practica_estudiante_idx ON practica (estudiante_id);
CREATE INDEX IF NOT EXISTS practica_tutor_laboral_idx ON practica (tutor_laboral_id);
CREATE INDEX IF NOT EXISTS practica_convenio_idx ON practica (convenio_id);

-- ---------------------------------------------------------------------
-- Planificación (Anexo 2), feriados, documentos y formatos
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS feriado (
    fecha   DATE PRIMARY KEY,
    nombre  VARCHAR(80) NOT NULL
);

CREATE TABLE IF NOT EXISTS actividad_plan (
    id           INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id  INTEGER  NOT NULL REFERENCES practica(id) ON DELETE CASCADE,
    fecha        DATE     NOT NULL,
    horas        SMALLINT NOT NULL CHECK (horas BETWEEN 1 AND 8),
    actividad    VARCHAR(300) NOT NULL DEFAULT '',
    CONSTRAINT actividad_plan_uq UNIQUE (practica_id, fecha)
);

CREATE TABLE IF NOT EXISTS documento (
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
CREATE INDEX IF NOT EXISTS documento_practica_idx ON documento (practica_id, tipo, numero, id DESC);

CREATE TABLE IF NOT EXISTS formato (
    tipo             VARCHAR(20)  PRIMARY KEY,
    nombre_archivo   VARCHAR(200) NOT NULL,
    contenido        BYTEA        NOT NULL,
    actualizado_por  INTEGER      NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    actualizado_en   TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Resoluciones individuales, visitas e imprevistos
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS resolucion (
    id           INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id  INTEGER     NOT NULL REFERENCES practica(id) ON DELETE RESTRICT,
    tipo         VARCHAR(6)  NOT NULL CHECK (tipo IN ('inicio', 'fin')),
    numero       VARCHAR(60) NOT NULL CHECK (length(btrim(numero)) > 0),
    fecha        DATE        NOT NULL,
    emitida_por  INTEGER     NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    creada_en    TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT resolucion_una_por_tipo_uq UNIQUE (practica_id, tipo)
);
CREATE UNIQUE INDEX IF NOT EXISTS resolucion_numero_uq ON resolucion (lower(numero));

CREATE TABLE IF NOT EXISTS visita (
    id              INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    practica_id     INTEGER     NOT NULL REFERENCES practica(id) ON DELETE CASCADE,
    fecha           DATE        NOT NULL,
    cumple          BOOLEAN     NOT NULL,
    observaciones   TEXT        NOT NULL,
    registrada_por  INTEGER     NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    creada_en       TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS imprevisto (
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

-- Las tablas guardan datos personales: no quedan expuestas por la API de Supabase
-- (la aplicación entra como propietaria de las tablas y no se ve afectada).
DO $$
DECLARE t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY['requisito_carrera', 'tutor_empresa', 'memo', 'practica', 'feriado', 'actividad_plan',
                             'documento', 'formato', 'resolucion', 'visita', 'imprevisto'] LOOP
        EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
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
