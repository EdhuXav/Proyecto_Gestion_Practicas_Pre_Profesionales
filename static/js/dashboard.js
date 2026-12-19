/* SGPP - gráficos simples (SVG/HTML, sin librerías) y proyecciones lineales */
(function () {
  var NS = 'http://www.w3.org/2000/svg';
  var S = window.SGPP = {};

  // Regresión lineal simple: devuelve los próximos n valores proyectados.
  S.proyectar = function (v, n) {
    var m = v.length, sx = 0, sy = 0, sxy = 0, sxx = 0, i;
    for (i = 0; i < m; i++) { sx += i; sy += v[i]; sxy += i * v[i]; sxx += i * i; }
    var d = m * sxx - sx * sx, b = d ? (m * sxy - sx * sy) / d : 0, a = (sy - b * sx) / m, out = [];
    for (i = 0; i < n; i++) out.push(Math.max(0, Math.round(a + b * (m + i))));
    return out;
  };
  S.fecha = function (d) { return d.toLocaleDateString('es-EC', { day: '2-digit', month: 'short', year: 'numeric' }); };

  function el(name, attrs, parent) {
    var e = document.createElementNS(NS, name);
    for (var k in attrs) e.setAttribute(k, attrs[k]);
    if (parent) parent.appendChild(e);
    return e;
  }
  function txt(parent, x, y, t, attrs) {
    var e = el('text', Object.assign({ x: x, y: y, 'font-size': 11, fill: '#6b7280' }, attrs || {}), parent);
    e.textContent = t; return e;
  }

  // Gráfico de líneas: serie real (sólida) + proyección (punteada)
  S.line = function (id, o) {
    var box = document.getElementById(id); if (!box) return;
    var W = o.wide ? 1240 : 620, H = o.wide ? 280 : 250, L = 38, R = 28, T = 20, B = 32;
    var a = o.actual, p = o.proj || [], labels = o.labels, n = a.length + p.length;
    var max = Math.max.apply(null, a.concat(p, [1]));
    var step = Math.pow(10, Math.floor(Math.log10(max * 1.15 / 4))); step = step * (max * 1.15 / 4 / step > 5 ? 2 : 1); max = Math.ceil(max * 1.15 / 4 / step) * step * 4;
    var svg = el('svg', { viewBox: '0 0 ' + W + ' ' + H, role: 'img', 'aria-label': o.title || 'Gráfico' });
    var X = function (i) { return L + (W - L - R) * (n === 1 ? .5 : i / (n - 1)); };
    var Y = function (v) { return T + (H - T - B) * (1 - v / max); };
    for (var g = 0; g <= 4; g++) {
      var gv = max * g / 4, gy = Y(gv);
      el('line', { x1: L, x2: W - R, y1: gy, y2: gy, stroke: '#e5e9f0' }, svg);
      txt(svg, L - 6, gy + 4, Math.round(gv), { 'text-anchor': 'end' });
    }
    labels.forEach(function (l, i) { txt(svg, X(i), H - 10, l, { 'text-anchor': 'middle', fill: i >= a.length ? '#b45309' : '#6b7280' }); });
    if (p.length && a.length) {
      var x0 = X(a.length - 1);
      el('rect', { x: x0, y: T, width: W - R - x0, height: H - T - B, fill: '#fdf3dc', opacity: .55 }, svg);
    }
    var pts = a.map(function (v, i) { return X(i) + ',' + Y(v); }).join(' ');
    el('polyline', { points: pts, fill: 'none', stroke: '#1a7504', 'stroke-width': 2.5 }, svg);
    if (p.length) {
      var pp = (a.length ? [X(a.length - 1) + ',' + Y(a[a.length - 1])] : []).concat(p.map(function (v, i) { return X(a.length + i) + ',' + Y(v); }));
      el('polyline', { points: pp.join(' '), fill: 'none', stroke: '#faa732', 'stroke-width': 2.5, 'stroke-dasharray': '6 5' }, svg);
    }
    a.forEach(function (v, i) { el('circle', { cx: X(i), cy: Y(v), r: 4, fill: '#1a7504' }, svg); txt(svg, X(i), Y(v) - 9, v, { 'text-anchor': 'middle', fill: '#1a7504', 'font-weight': 700 }); });
    p.forEach(function (v, i) { var x = X(a.length + i); el('circle', { cx: x, cy: Y(v), r: 4, fill: '#fff', stroke: '#faa732', 'stroke-width': 2 }, svg); txt(svg, x, Y(v) - 9, v, { 'text-anchor': 'middle', fill: '#92600a', 'font-weight': 700 }); });
    box.innerHTML = ''; box.appendChild(svg);
    var lg = document.createElement('div'); lg.className = 'lg';
    lg.innerHTML = (a.length ? '<span><i style="background:#1a7504"></i>' + (o.nameA || 'Real') + '</span>' : '') + (p.length ? '<span><i class="dash"></i>' + (o.nameP || 'Proyección') + '</span>' : '');
    box.appendChild(lg);
  };

  // Barras horizontales. items: {label, value, max, color, note}
  S.bars = function (id, items, o) {
    var box = document.getElementById(id); if (!box) return; o = o || {};
    var top = o.max || Math.max.apply(null, items.map(function (i) { return i.max || i.value; }).concat([1]));
    box.innerHTML = items.map(function (i) {
      var w = Math.min(100, Math.round(100 * i.value / (i.max || top)));
      return '<div class="hbar"><div class="hbar__top"><span>' + i.label + '</span><b>' + i.value + (i.max ? ' / ' + i.max : '') + (o.unit || '') + '</b></div>' +
        '<div class="hbar__track"><div class="hbar__fill" style="width:' + w + '%;background:' + (i.color || '#1a7504') + '"></div></div>' +
        (i.note ? '<small>' + i.note + '</small>' : '') + '</div>';
    }).join('');
  };

  // Dona. parts: {label, value, color}
  S.donut = function (id, parts, centro) {
    var box = document.getElementById(id); if (!box) return;
    var tot = parts.reduce(function (s, x) { return s + x.value; }, 0) || 1, r = 52, c = 2 * Math.PI * r, off = 0;
    var svg = el('svg', { viewBox: '0 0 140 140', width: 150, height: 150, role: 'img' });
    el('circle', { cx: 70, cy: 70, r: r, fill: 'none', stroke: '#eceff3', 'stroke-width': 18 }, svg);
    parts.forEach(function (x) {
      var len = c * x.value / tot;
      el('circle', { cx: 70, cy: 70, r: r, fill: 'none', stroke: x.color, 'stroke-width': 18, 'stroke-dasharray': len + ' ' + (c - len), 'stroke-dashoffset': -off, transform: 'rotate(-90 70 70)' }, svg);
      off += len;
    });
    txt(svg, 70, 68, tot, { 'text-anchor': 'middle', 'font-size': 24, 'font-weight': 700, fill: '#1a7504' });
    txt(svg, 70, 84, centro || 'total', { 'text-anchor': 'middle' });
    box.innerHTML = '';
    var wrap = document.createElement('div'); wrap.className = 'donut'; wrap.appendChild(svg);
    var lg = document.createElement('ul'); lg.className = 'donut__lg';
    lg.innerHTML = parts.map(function (x) { return '<li><i style="background:' + x.color + '"></i>' + x.label + '<b>' + x.value + '</b></li>'; }).join('');
    wrap.appendChild(lg); box.appendChild(wrap);
  };

  S.set = function (id, html) { var e = document.getElementById(id); if (e) e.innerHTML = html; };
})();
