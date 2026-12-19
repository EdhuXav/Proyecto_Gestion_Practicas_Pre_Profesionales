# Modelos generados con inspectdb y ajustados manualmente.
# Tablas de negocio: managed = False (ya existen en Supabase/PostgreSQL).
from datetime import time

from django.db import models
from django.utils import timezone


class Facultad(models.Model):
    nombre = models.CharField(max_length=150)
    creada_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'facultad'

    def __str__(self):
        return self.nombre


class Carrera(models.Model):
    facultad = models.ForeignKey(Facultad, models.DO_NOTHING)
    nombre = models.CharField(max_length=150)
    min_asignaturas = models.SmallIntegerField()
    creada_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'carrera'
        unique_together = (('facultad', 'nombre'),)

    def __str__(self):
        return self.nombre


class Usuario(models.Model):
    cedula = models.CharField(unique=True, max_length=10)
    nombres = models.CharField(max_length=80)
    apellidos = models.CharField(max_length=80)
    correo = models.CharField(max_length=120)
    password_hash = models.TextField()
    ROLES = [
        ('estudiante', 'Estudiante'), ('tutor_academico', 'Tutor Académico'), ('tutor_laboral', 'Tutor Laboral'),
        ('coord_area', 'Coordinador de Área'), ('coordinador', 'Coordinador de Carrera'),
        ('administrador', 'Administrador'),
    ]
    rol = models.CharField(max_length=15, choices=ROLES)
    carrera = models.ForeignKey(Carrera, models.DO_NOTHING, blank=True, null=True)
    ciudad = models.CharField(max_length=80, blank=True, null=True)
    sector = models.CharField(max_length=80, blank=True, null=True)
    activo = models.BooleanField(default=True)
    creado_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'usuario'

    def __str__(self):
        return f'{self.nombres} {self.apellidos}'.strip()


class Sesion(models.Model):
    token = models.CharField(primary_key=True, max_length=64)
    usuario = models.ForeignKey(Usuario, models.CASCADE)
    creada_en = models.DateTimeField(default=timezone.now)
    expira_en = models.DateTimeField()

    class Meta:
        managed = False
        db_table = 'sesion'


class Periodo(models.Model):
    nombre = models.CharField(max_length=60)
    fecha_inicio = models.DateField()
    fecha_fin = models.DateField()
    estado = models.CharField(max_length=12)
    creado_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'periodo'

    def __str__(self):
        return self.nombre


class Empresa(models.Model):
    nombre = models.CharField(max_length=150)
    ruc = models.CharField(max_length=13)
    ciudad = models.CharField(max_length=80)
    sector = models.CharField(max_length=80)
    telefono = models.CharField(max_length=20, blank=True, null=True)
    correo_contacto = models.CharField(max_length=120, blank=True, null=True)
    responsable_laboral = models.CharField(max_length=120)
    direccion = models.CharField(max_length=200, blank=True, null=True)
    actividad = models.TextField(blank=True, null=True)
    es_interna = models.BooleanField(default=False)
    creada_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'empresa'

    def __str__(self):
        return self.nombre


class Convenio(models.Model):
    empresa = models.ForeignKey(Empresa, models.DO_NOTHING)
    fecha_inicio = models.DateField()
    fecha_fin = models.DateField()
    tipo = models.CharField(max_length=10, default='especifico', choices=[('especifico', 'Específico'), ('marco', 'Marco')])
    cupos = models.SmallIntegerField(blank=True, null=True)
    creado_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'convenio'


class SolicitudCorreccion(models.Model):
    estudiante = models.ForeignKey(Usuario, models.DO_NOTHING)
    campo = models.CharField(max_length=12)
    valor_anterior = models.TextField()
    valor_nuevo = models.TextField()
    estado = models.CharField(max_length=10)
    resuelta_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='resuelta_por', related_name='solicitudcorreccion_resuelta_por_set', blank=True, null=True)
    creada_en = models.DateTimeField(default=timezone.now)
    resuelta_en = models.DateTimeField(blank=True, null=True)
    justificacion = models.TextField(blank=True, null=True)
    motivo_rechazo = models.TextField(blank=True, null=True)

    class Meta:
        managed = False
        db_table = 'solicitud_correccion'


class Bitacora(models.Model):
    id = models.BigAutoField(primary_key=True)
    usuario = models.ForeignKey(Usuario, models.SET_NULL, blank=True, null=True)
    accion = models.CharField(max_length=30)
    entidad = models.CharField(max_length=40)
    entidad_id = models.IntegerField(blank=True, null=True)
    detalle = models.TextField(blank=True, null=True)
    fecha = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'bitacora'


class Notificacion(models.Model):
    usuario = models.ForeignKey(Usuario, models.CASCADE)
    correo = models.CharField(max_length=120)
    evento = models.CharField(max_length=120)
    asunto = models.CharField(max_length=200)
    cuerpo = models.TextField()
    estado = models.CharField(max_length=10, default='enviado')
    error = models.TextField(blank=True, null=True)
    reintentos = models.SmallIntegerField(default=0)
    periodo = models.ForeignKey(Periodo, models.SET_NULL, blank=True, null=True)
    creada_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'notificacion'


# ---------------------------------------------------------------------
# Flujo de prácticas laborales (sql/08_flujo_practicas_laborales.sql)
# ---------------------------------------------------------------------
class RequisitoCarrera(models.Model):
    carrera = models.OneToOneField(Carrera, models.CASCADE, primary_key=True, related_name='requisito')
    siglas = models.CharField(max_length=15, default='')
    semestre_minimo = models.SmallIntegerField(default=7)
    asignatura = models.CharField(max_length=120, default='Aplicaciones Distribuidas')
    horas_totales = models.SmallIntegerField(default=240)

    class Meta:
        managed = False
        db_table = 'requisito_carrera'


class TutorEmpresa(models.Model):
    usuario = models.OneToOneField(Usuario, models.CASCADE, primary_key=True, related_name='tutoria')
    empresa = models.ForeignKey(Empresa, models.DO_NOTHING)

    class Meta:
        managed = False
        db_table = 'tutor_empresa'


class Memo(models.Model):
    periodo = models.ForeignKey(Periodo, models.DO_NOTHING)
    tipo = models.CharField(max_length=6)
    numero = models.CharField(max_length=60)
    fecha = models.DateField()
    emitido_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='emitido_por')
    creado_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'memo'


class Practica(models.Model):
    """Expediente de prácticas de un estudiante en un período."""
    ESTADOS = [
        ('habilitado', 'Debe elegir lugar'), ('preferencia', 'Espera asignación de lugar'),
        ('asignado', 'Entrega de documentos'), ('docs_inicio', 'Espera memo de inicio'),
        ('memo_inicio', 'Espera resolución de inicio'), ('en_practica', 'En prácticas'),
        ('cierre', 'Espera memo de fin'), ('memo_fin', 'Espera resolución de fin'),
        ('finalizado', 'Finalizado'), ('ayudantia', 'Ayudantía en revisión'), ('retirado', 'Retirado'),
    ]
    periodo = models.ForeignKey(Periodo, models.DO_NOTHING)
    carrera = models.ForeignKey(Carrera, models.DO_NOTHING)
    cedula = models.CharField(max_length=10)
    apellidos = models.CharField(max_length=80)
    nombres = models.CharField(max_length=80)
    correo = models.CharField(max_length=120, blank=True, null=True)
    semestre = models.SmallIntegerField()
    condicion = models.CharField(max_length=12, choices=[('aprobada', 'Aprobada'), ('matriculado', 'Matriculado')])
    estudiante = models.ForeignKey(Usuario, models.DO_NOTHING, blank=True, null=True, related_name='practicas')
    enviado_en = models.DateTimeField(blank=True, null=True)
    modalidad = models.CharField(max_length=10, default='empresa')
    estado = models.CharField(max_length=12, default='habilitado', choices=ESTADOS)
    preferencia = models.CharField(max_length=10, blank=True, null=True)
    pref_empresa = models.ForeignKey(Empresa, models.SET_NULL, blank=True, null=True, related_name='+')
    pref_detalle = models.TextField(blank=True, null=True)
    empresa = models.ForeignKey(Empresa, models.DO_NOTHING, blank=True, null=True)
    convenio = models.ForeignKey(Convenio, models.DO_NOTHING, blank=True, null=True)
    tutor_laboral = models.ForeignKey(Usuario, models.DO_NOTHING, blank=True, null=True, related_name='practicantes')
    asignado_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='asignado_por', blank=True, null=True, related_name='+')
    asignado_en = models.DateTimeField(blank=True, null=True)
    dias_laborales = models.CharField(max_length=7, default='12345')
    horas_diarias = models.SmallIntegerField(default=8)
    hora_entrada = models.TimeField(default=time(8, 0))
    fecha_inicio = models.DateField(blank=True, null=True)
    fecha_fin = models.DateField(blank=True, null=True)
    horas_totales = models.SmallIntegerField(default=240)
    horas_reconocidas = models.SmallIntegerField(default=0)
    reanudacion = models.DateField(blank=True, null=True)
    memo_inicio = models.ForeignKey(Memo, models.DO_NOTHING, blank=True, null=True, related_name='practicas_inicio')
    memo_fin = models.ForeignKey(Memo, models.DO_NOTHING, blank=True, null=True, related_name='practicas_fin')
    motivo_retiro = models.TextField(blank=True, null=True)
    creado_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='creado_por', related_name='+')
    creado_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'practica'
        unique_together = (('periodo', 'cedula'),)

    def __str__(self):
        return f'{self.apellidos} {self.nombres}'.strip()

    @property
    def lugar(self):
        return 'Ayudantía de cátedra' if self.modalidad == 'ayudantia' else (self.empresa.nombre if self.empresa_id else '')


class Feriado(models.Model):
    fecha = models.DateField(primary_key=True)
    nombre = models.CharField(max_length=80)

    class Meta:
        managed = False
        db_table = 'feriado'


class ActividadPlan(models.Model):
    practica = models.ForeignKey(Practica, models.CASCADE, related_name='plan')
    fecha = models.DateField()
    horas = models.SmallIntegerField()
    actividad = models.CharField(max_length=300, default='')

    class Meta:
        managed = False
        db_table = 'actividad_plan'


class Documento(models.Model):
    practica = models.ForeignKey(Practica, models.CASCADE, related_name='documentos')
    tipo = models.CharField(max_length=20)
    numero = models.SmallIntegerField(default=1)
    horas = models.SmallIntegerField(blank=True, null=True)
    nombre_archivo = models.CharField(max_length=200)
    contenido = models.BinaryField()
    tamano_bytes = models.IntegerField()
    estado = models.CharField(max_length=10, default='pendiente')
    observacion = models.TextField(blank=True, null=True)
    subido_en = models.DateTimeField(default=timezone.now)
    revisado_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='revisado_por', blank=True, null=True)
    revisado_en = models.DateTimeField(blank=True, null=True)

    class Meta:
        managed = False
        db_table = 'documento'


class Formato(models.Model):
    tipo = models.CharField(primary_key=True, max_length=20)
    nombre_archivo = models.CharField(max_length=200)
    contenido = models.BinaryField()
    actualizado_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='actualizado_por')
    actualizado_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'formato'


class Resolucion(models.Model):
    practica = models.ForeignKey(Practica, models.DO_NOTHING, related_name='resoluciones')
    tipo = models.CharField(max_length=6)
    numero = models.CharField(max_length=60)
    fecha = models.DateField()
    emitida_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='emitida_por')
    creada_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'resolucion'
        unique_together = (('practica', 'tipo'),)


class Visita(models.Model):
    practica = models.ForeignKey(Practica, models.CASCADE, related_name='visitas')
    fecha = models.DateField()
    cumple = models.BooleanField()
    observaciones = models.TextField()
    registrada_por = models.ForeignKey(Usuario, models.DO_NOTHING, db_column='registrada_por')
    creada_en = models.DateTimeField(default=timezone.now)

    class Meta:
        managed = False
        db_table = 'visita'


class Imprevisto(models.Model):
    practica = models.ForeignKey(Practica, models.CASCADE, related_name='imprevistos')
    fecha = models.DateField()
    descripcion = models.TextField()
    estado = models.CharField(max_length=10, default='reportado')
    horas_cumplidas = models.SmallIntegerField(blank=True, null=True)
    nota_laboral = models.TextField(blank=True, null=True)
    nota_academica = models.TextField(blank=True, null=True)
    resultado = models.CharField(max_length=10, blank=True, null=True)
    nota_coordinacion = models.TextField(blank=True, null=True)
    creado_en = models.DateTimeField(default=timezone.now)
    resuelto_en = models.DateTimeField(blank=True, null=True)

    class Meta:
        managed = False
        db_table = 'imprevisto'
