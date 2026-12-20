# Reglas de arquitectura
- Prohibido usar el ORM de Django para consultar o escribir datos.
- Toda lectura va por vistas v_* o funciones fn_*.
- Toda escritura va por procedimientos sp_* (CALL).
- Todo programable se guarda en sql/programables/ y se ejecuta en la base de desarrollo.
- Usar siempre parámetros (%s) en cursor.execute, nunca concatenar texto.
- Los programables actuales usan un modelo antiguo (convocatoria, inscripcion, asignacion). Adaptarlos al modelo vigente o eliminarlos si ya no se usan.
- Un commit local por módulo. No hacer push.
- Leer y escribir archivos en UTF-8 sin BOM.