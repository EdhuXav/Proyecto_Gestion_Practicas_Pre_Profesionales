/* SIGPP - marco común: reloj del pie, menú de usuario, volver arriba y módulos de inicio */
(function () {
  // Reloj (hora de Ecuador)
  var reloj = document.getElementById('reloj');
  function hora() {
    reloj.textContent = new Date().toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit', timeZone: 'America/Guayaquil' });
  }
  if (reloj) { hora(); setInterval(hora, 10000); }

  // Volver arriba
  var sube = document.getElementById('toTop');
  if (sube) {
    addEventListener('scroll', function () { sube.hidden = window.scrollY < 200; }, { passive: true });
    sube.addEventListener('click', function (e) { e.preventDefault(); window.scrollTo({ top: 0, behavior: 'smooth' }); });
  }

  // Los menús de período y de usuario se cierran al hacer clic fuera o con Escape
  var menus = [].slice.call(document.querySelectorAll('details.user'));
  document.addEventListener('click', function (e) { menus.forEach(function (m) { if (!m.contains(e.target)) m.open = false; }); });
  document.addEventListener('keydown', function (e) { if (e.key === 'Escape') menus.forEach(function (m) { m.open = false; }); });

  // Módulos de inicio: favoritos (se guardan en este navegador) y buscador
  var caja = document.getElementById('modulos');
  if (!caja) return;
  var mods = [].slice.call(caja.querySelectorAll('.mod'));
  var clave = 'sigpp_favoritos', favs = [];
  try { favs = JSON.parse(localStorage.getItem(clave)) || []; } catch (e) {}

  function pintar() {
    mods.forEach(function (m) {
      var fav = favs.indexOf(m.getAttribute('data-mod')) !== -1;
      m.classList.toggle('is-fav', fav);
      m.querySelector('.mod__star').setAttribute('aria-pressed', fav);
    });
    mods.filter(function (m) { return m.classList.contains('is-fav'); })
      .concat(mods.filter(function (m) { return !m.classList.contains('is-fav'); }))
      .forEach(function (m) { caja.appendChild(m); });
  }
  caja.addEventListener('click', function (e) {
    var b = e.target.closest('.mod__star'); if (!b) return;
    var id = b.closest('.mod').getAttribute('data-mod'), i = favs.indexOf(id);
    if (i === -1) favs.push(id); else favs.splice(i, 1);
    try { localStorage.setItem(clave, JSON.stringify(favs)); } catch (err) {}
    pintar(); b.focus();
  });
  pintar();

  function limpio(t) { return t.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, ''); }
  var q = document.getElementById('buscarModulo'), vacio = document.getElementById('sinModulos');
  if (q) q.addEventListener('input', function () {
    var t = limpio(q.value.trim()), n = 0;
    mods.forEach(function (m) { m.hidden = limpio(m.textContent).indexOf(t) === -1; if (!m.hidden) n++; });
    vacio.hidden = n > 0;
  });
})();
