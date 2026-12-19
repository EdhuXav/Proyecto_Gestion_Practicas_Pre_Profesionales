# Reglas del proyecto

- Codificación: SIEMPRE lee y escribe todos los archivos (.html, .py, .js, .css) estrictamente en UTF-8 sin BOM. Nunca uses comandos de PowerShell (`Set-Content`, `Out-File`) sin `-Encoding utf8` ni edites archivos en ANSI/Windows-1252.
- Preservar español: No dañes ni reemplaces tildes, eñes (`ñ`) ni signos (`¿`, `¡`).
- Modelos: Mantén `managed = False` en todos los modelos de `core/models.py`.
- Diseño UI: Respeta estrictamente el diseño y layout original del prototipo en `templates/` y `static/css/sgpp.css`. Nunca agregues tarjetas ni formularios fijos encima de las tablas: usa modales para crear/editar y mantén barras de filtros, inputs y botones bien alineados con Flexbox/Grid.
- Nomenclatura: En la interfaz, la bitácora se muestra como "Auditoría del sistema".