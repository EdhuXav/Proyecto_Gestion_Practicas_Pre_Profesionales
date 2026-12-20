# SIGPP – proceso de prácticas laborales

## 1. Antes de usar (una sola vez)
Ejecuta en el editor SQL de Supabase, en este orden:

1. Solo en una base nueva: `sql/schema.sql` (borra y vuelve a crear las tablas) y `sql/07_modulos_faltantes.sql`.
2. `sql/08_flujo_practicas_laborales.sql`.
3. Todos los archivos de `sql/programables/`, por su número: 01, 02, 03, 05, 10 a 16 y, al final, `17_limpieza.sql`,
   que quita los programables del modelo anterior.

Salvo `schema.sql`, son repetibles y no borran tablas ni registros.
Las tablas del flujo anterior (convocatorias, vacantes, inscripciones…) quedan en la base sin usarse.

Para la presentación, `sql/demo_cursores_disparadores.sql` muestra los 10 cursores y los 10 disparadores con datos
de ejemplo que se deshacen al final.

## 2. Ejecutar
```
venv\Scripts\activate
python manage.py runserver
```

## 3. Roles
| Rol | Qué hace |
|---|---|
| Administrador | Cuentas, carreras y sus requisitos, Auditoría del sistema |
| Coordinador de Carrera | Períodos, listado de habilitados, resoluciones, formatos y feriados, decide los imprevistos |
| Tutor Académico (tutora de prácticas) | Empresas, convenios, tutores laborales, asignación, revisión de documentos, memos y visitas |
| Coordinador de Área | Lo mismo que la tutora, para suplirla; además puede aprobar los documentos finales |
| Tutor Laboral | Aprueba el documento técnico y el informe final; confirma imprevistos |
| Estudiante | Elige lugar, planifica, sube documentos y reporta imprevistos |

## 4. Recorrido
1. Administrador: crea las cuentas de Tutor Académico y Coordinador de Área, y revisa los requisitos de la carrera.
2. Coordinador: en *Estudiantes habilitados* carga el reporte del SGA y lo envía a la tutora.
   El CSV lleva las columnas `cedula;apellidos;nombres;correo;semestre;condicion`.
3. Tutora: registra *Empresas*, *Convenios* (tipo, vigencia y cupos) y *Tutores laborales*.
4. Estudiante: elige un convenio, propone otra empresa, deja decidir a la tutora o canjea su ayudantía de cátedra.
5. Tutora: asigna el lugar. El sistema reparte las 240 horas sin feriados ni días no laborables.
6. Estudiante: describe sus actividades, descarga los anexos llenos, los firma y los sube. La tutora los revisa.
7. Tutora: emite el memo de inicio. Coordinador: emite la resolución individual de inicio.
8. Estudiante: sube un informe por mes. La tutora los revisa y registra sus visitas.
9. Al completar las horas, el estudiante sube el documento técnico y el informe final; los aprueba el tutor laboral.
10. Tutora: emite el memo de culminación. Coordinador: emite la resolución de fin.

Imprevistos: estudiante → tutor laboral → tutora → coordinación (continúa, se reconocen horas o se retira).
La *Matriz de prácticas* se genera sola y se exporta para Excel.

## 5. Notas
- El estudiante se enlaza a su expediente por la cédula con la que se registra.
- Las resoluciones se descargan en PDF para enviarlas por Quipux, que es un sistema aparte.
- Revisa cada año los feriados en *Formatos y feriados* (el SQL carga las fechas originales, sin traslados).
- Correos: por defecto salen en la consola y quedan en *Notificaciones*. Para SMTP real define
  `EMAIL_BACKEND`, `EMAIL_HOST`, `EMAIL_PORT`, `EMAIL_HOST_USER` y `EMAIL_HOST_PASSWORD` en `.env`.
- Las reglas del proceso están en `core/flujo.py` y los módulos de cada rol en `core/menu.py`.
