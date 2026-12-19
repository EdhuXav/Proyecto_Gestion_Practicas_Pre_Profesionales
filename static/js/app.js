/* SGPP - script comun: muestra el usuario de la sesion (servidor) y limpia legado localStorage */
(function () {
  // Limpia la sesion demo anterior basada en localStorage (ya no se usa).
  try { localStorage.removeItem('sgpp_sesion'); } catch (e) {}

  // El nombre/rol se renderizan desde el servidor via template/contexto.
  // Este bloque solo actua como respaldo si se inyectan data-attributes.
  var root = document.body;
  if (!root) return;
  var nombre = root.getAttribute('data-user-name');
  var rol = root.getAttribute('data-user-role');
  if (!nombre) return;

  var strong = document.querySelector('.user__txt strong');
  var span = document.querySelector('.user__txt span');
  var av = document.querySelector('.user__avatar');
  if (strong) strong.textContent = nombre;
  if (span && rol) span.textContent = rol;
  if (av) av.textContent = nombre.charAt(0).toUpperCase();
})();


/* SGPP - modales y filtros de tablas (comunes a todas las páginas) */
(function () {
  function abrir(id) {
    var m = document.getElementById(id); if (!m) return;
    m.classList.add('is-open'); m.setAttribute('aria-hidden', 'false'); document.body.style.overflow = 'hidden';
  }
  function cerrar(m) {
    if (typeof m === 'string') m = document.getElementById(m); if (!m) return;
    m.classList.remove('is-open'); m.setAttribute('aria-hidden', 'true');
    if (!document.querySelector('.modal-backdrop.is-open')) document.body.style.overflow = '';
  }
  window.SGPP = window.SGPP || {};
  window.SGPP.abrir = abrir; window.SGPP.cerrar = cerrar;

  function preparar(modal, modo) {
    var f = modal.querySelector('form');
    if (modo === 'nuevo' && f) f.reset();
    modal.querySelectorAll('[data-default]').forEach(function (el) { if (modo === 'nuevo') el.value = el.getAttribute('data-default'); });
    var h = modal.querySelector('[data-title-new]');
    if (h) h.textContent = h.getAttribute(modo === 'nuevo' ? 'data-title-new' : 'data-title-edit') || h.textContent;
    modal.querySelectorAll('[data-only]').forEach(function (el) { el.hidden = el.getAttribute('data-only') !== modo; });
  }
  window.SGPP.preparar = preparar;

  document.addEventListener('click', function (e) {
    var o = e.target.closest('[data-modal-open]');
    if (o) {
      var mo = document.getElementById(o.getAttribute('data-modal-open'));
      if (mo) preparar(mo, 'nuevo');
      abrir(o.getAttribute('data-modal-open')); return;
    }
    var c = e.target.closest('[data-modal-close]');
    if (c) { cerrar(c.getAttribute('data-modal-close')); return; }
    if (e.target.classList && e.target.classList.contains('modal-backdrop')) cerrar(e.target);
  });
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape') document.querySelectorAll('.modal-backdrop.is-open').forEach(cerrar);
  });

  /* Filtro de filas: filas con [data-row]; buscador [data-filter-q]; selects [data-filter="clave"]
     (la fila tiene data-clave). Un valor vacío, "todos" o "todas" no filtra. */
  function filtrar() {
    var filas = [].slice.call(document.querySelectorAll('[data-row]'));
    if (!filas.length) return;
    var q = document.querySelector('[data-filter-q]');
    var texto = q ? q.value.trim().toLowerCase() : '';
    var sels = [].slice.call(document.querySelectorAll('select[data-filter]'));
    var n = 0;
    filas.forEach(function (f) {
      var ok = !texto || (f.getAttribute('data-search') || f.textContent).toLowerCase().indexOf(texto) !== -1;
      sels.forEach(function (s) {
        var v = s.value; if (!v || v === 'todos' || v === 'todas') return;
        if ((f.getAttribute('data-' + s.getAttribute('data-filter')) || '') !== v) ok = false;
      });
      f.hidden = !ok; if (ok) n++;
    });
    document.querySelectorAll('[data-count]').forEach(function (el) { el.textContent = n; });
    document.querySelectorAll('[data-empty]').forEach(function (el) { el.hidden = n > 0; });
    document.dispatchEvent(new CustomEvent('sgpp:filtrado', { detail: { visibles: n } }));
  }
  window.SGPP.filtrar = filtrar;
  document.addEventListener('input', function (e) {
    if (e.target.matches('[data-filter-q], select[data-filter]')) filtrar();
  });
  document.addEventListener('change', function (e) {
    if (e.target.matches('select[data-filter]')) filtrar();
    if (e.target.matches('select[data-autosubmit]') && e.target.form) e.target.form.submit();
  });
  document.addEventListener('DOMContentLoaded', filtrar);
  if (document.readyState !== 'loading') filtrar();

  /* Botones que llenan un modal de edición: data-fill-modal="idModal" y data-f-<campo>="valor" */
  document.addEventListener('click', function (e) {
    var b = e.target.closest('[data-fill-modal]'); if (!b) return;
    var modal = document.getElementById(b.getAttribute('data-fill-modal')); if (!modal) return;
    preparar(modal, 'editar');
    [].slice.call(b.attributes).forEach(function (a) {
      if (a.name.indexOf('data-f-') !== 0) return;
      var campo = a.name.slice(7);
      var el = modal.querySelector('[data-campo="' + campo + '"]'); if (!el) return;
      if (el.tagName === 'INPUT' || el.tagName === 'SELECT' || el.tagName === 'TEXTAREA') el.value = a.value;
      else el.textContent = a.value;
    });
    abrir(modal.id);
  });
})();
