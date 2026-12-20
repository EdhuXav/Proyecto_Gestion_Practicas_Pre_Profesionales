# Proyecto_Gestion_Practicas_Pre_Profesionales
Repositorio que alojará el proyecto de semestre para la materia Administración de Bases de Datos

SIGPP gestiona las prácticas laborales de la UTEQ, desde el listado de estudiantes habilitados hasta la resolución
de fin. Usa Django y PostgreSQL (Supabase). No usa el ORM para consultar ni escribir datos: lee con vistas y funciones
y escribe con procedimientos almacenados.

## Requisitos
- Una versión de Python compatible con Django 6.1.
- PostgreSQL 14 o superior, o un proyecto de Supabase.

## 1. Preparar el proyecto
```
python -m venv venv
venv\Scripts\activate
pip install -r requirements.txt
```

Crea un archivo `.env` en la raíz con los datos de conexión. No lo subas al repositorio:
```
DB_NAME=
DB_USER=
DB_PASSWORD=
DB_HOST=
DB_PORT=5432
```

Con un PostgreSQL local sin SSL añade `DB_SSLMODE=disable`. Crea esa base en UTF-8 y con una configuración regional que
no sea `C`: con `C`, `Ñ` y `ñ` cuentan como letras distintas al buscar repetidos. Para publicar el sistema define también `SECRET_KEY`,
`DEBUG=False` y `ALLOWED_HOSTS`.

## 2. Instalar la base de datos
Ejecuta los archivos completos en el editor SQL de Supabase, en este orden:

| Orden | Archivo | Contenido |
|---|---|---|
| 1 | `sql/schema.sql` | 21 tablas, índices y feriados. **Solo en una base nueva** |
| 2 | `sql/programables/04_vistas.sql` | 28 vistas |
| 3 | `sql/programables/01_funciones.sql` | 33 funciones de lectura |
| 4 | `sql/programables/02_disparadores.sql` | 10 disparadores y la regla de datos fijos del usuario |
| 5 | `sql/programables/03_cursores.sql` | 10 funciones con cursores |
| 6 | `sql/programables/05_procedimientos.sql` | 53 procedimientos almacenados |

Las vistas (04) van antes que las funciones (01) porque varias funciones las usan. Con el orden numérico, la
instalación falla.

- `schema.sql` no borra nada: si las tablas ya existen, se detiene sin cambiar la base.
- Los cinco programables son repetibles. Para actualizar una base con el modelo actual, ejecuta solo esos cinco.
- Una base que todavía tenga los programables del modelo anterior necesita antes otros pasos:
  ver `sql/PENDIENTES_LIMPIEZA.md`.
- No hace falta `python manage.py migrate`. Al arrancar, Django avisa de migraciones pendientes; puedes ignorarlo.

## 3. Crear la primera cuenta de administrador
Una base nueva no tiene usuarios. Abre `python manage.py shell` y ejecuta estas líneas con tus datos:
```python
from getpass import getpass
from django.contrib.auth.hashers import make_password
from core.bd import valor
datos = ['0000000000', 'Nombres', 'Apellidos', 'correo@uteq.edu.ec', make_password(getpass('Contraseña: ')), 'administrador']
valor('CALL sp_crear_usuario(%s, %s, %s, %s, %s, %s, NULL, NULL, NULL)', datos)
```

Muestra el número de la cuenta creada. Después, desde el sistema, esa cuenta crea la facultad, la carrera y las cuentas
de coordinación y tutoría.

## 4. Ejecutar
```
python manage.py runserver
```

## Más información
- `LEEME_MODULOS.md`: roles, recorrido del proceso y programables que usa cada pantalla.
- `sql/demo_cursores_disparadores.sql`: demostración de los cursores y disparadores. Deshace todo al final.
- `CLAUDE.md`: reglas de arquitectura.
