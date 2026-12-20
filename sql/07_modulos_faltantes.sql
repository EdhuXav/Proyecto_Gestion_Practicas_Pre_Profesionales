-- =====================================================================
-- 07_modulos_faltantes.sql
-- Tablas y ajustes necesarios para los módulos que antes eran solo interfaz:
--   delegación, propuestas de asignación, notificaciones y desistimientos.
-- Es repetible (se puede ejecutar más de una vez). Ejecutar en el editor SQL
-- de Supabase DESPUÉS de schema.sql y ANTES de 08_flujo_practicas_laborales.sql.
-- =====================================================================

-- Rol nuevo: coordinador de área (opera las convocatorias que se le delegan).
ALTER TABLE usuario DROP CONSTRAINT IF EXISTS usuario_rol_check;
ALTER TABLE usuario ADD CONSTRAINT usuario_rol_check
    CHECK (rol IN ('estudiante', 'coordinador', 'coord_area', 'administrador'));

-- Delegación de convocatorias al coordinador de área.
CREATE TABLE IF NOT EXISTS delegacion (
    id               INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    convocatoria_id  INTEGER NOT NULL REFERENCES convocatoria(id) ON DELETE CASCADE,
    coordinador_id   INTEGER NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    asignado_por     INTEGER NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    asignado_en      TIMESTAMPTZ NOT NULL DEFAULT now(),
    vigente          BOOLEAN NOT NULL DEFAULT TRUE
);
CREATE UNIQUE INDEX IF NOT EXISTS delegacion_una_vigente_uq ON delegacion (convocatoria_id) WHERE vigente;
CREATE INDEX IF NOT EXISTS delegacion_coordinador_idx ON delegacion (coordinador_id);

-- Propuesta de asignación (la envía el coordinador de área; la firma el coordinador de carrera).
CREATE TABLE IF NOT EXISTS propuesta (
    id              INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    inscripcion_id  INTEGER NOT NULL REFERENCES inscripcion(id) ON DELETE CASCADE,
    empresa_id      INTEGER NOT NULL REFERENCES empresa(id) ON DELETE RESTRICT,
    propuesto_por   INTEGER NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    propuesto_en    TIMESTAMPTZ NOT NULL DEFAULT now(),
    estado          VARCHAR(10) NOT NULL DEFAULT 'enviada' CHECK (estado IN ('enviada', 'firmada')),
    firmada_por     INTEGER REFERENCES usuario(id) ON DELETE RESTRICT,
    firmada_en      TIMESTAMPTZ,
    CONSTRAINT propuesta_inscripcion_uq UNIQUE (inscripcion_id)
);

-- Registro de notificaciones por correo enviadas a los estudiantes.
CREATE TABLE IF NOT EXISTS notificacion (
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
CREATE INDEX IF NOT EXISTS notificacion_usuario_idx ON notificacion (usuario_id, creada_en DESC);

-- Historial de desistimientos (la inscripción se elimina y queda este registro).
CREATE TABLE IF NOT EXISTS desistimiento (
    id               INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    convocatoria_id  INTEGER NOT NULL REFERENCES convocatoria(id) ON DELETE RESTRICT,
    estudiante_id    INTEGER NOT NULL REFERENCES usuario(id) ON DELETE RESTRICT,
    empresa_id       INTEGER NOT NULL REFERENCES empresa(id) ON DELETE RESTRICT,
    motivo           TEXT,
    inscrito_en      TIMESTAMPTZ NOT NULL,
    desistio_en      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Solicitudes de corrección: justificación del estudiante y motivo de rechazo.
ALTER TABLE solicitud_correccion ADD COLUMN IF NOT EXISTS justificacion  TEXT;
ALTER TABLE solicitud_correccion ADD COLUMN IF NOT EXISTS motivo_rechazo TEXT;
