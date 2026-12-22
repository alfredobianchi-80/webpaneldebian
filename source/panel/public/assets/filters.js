/* Server Panel - filtri degli elenchi
 * Barra: <div class="filters" data-table="ID"> con campi [data-filter=chiave][data-type=text|multi|range]
 * Righe: <tr data-row data-f-chiave="valore"> (più valori separati da "|"; per gli intervalli un numero)
 * text  = parole separate da virgola, basta che una sia contenuta nel valore
 * multi = caselle di scelta, basta che uno dei valori della riga sia scelto
 * range = "10..20", "..20", "10.." o "10" (da 10 in su); unità del campo (data-unit) o suffisso K, M, G, T
 * I filtri restano nell'indirizzo della pagina (parametri f_<chiave>). */
(function () {
  'use strict';
  var MULT = {k: 1024, m: 1048576, g: 1073741824, t: 1099511627776};

  function num(s, unit) {
    var m = /^\s*(\d+(?:[.,]\d+)?)\s*([kmgt]?)b?\s*$/i.exec(s);
    if (!m) return NaN;
    return parseFloat(m[1].replace(',', '.')) * (m[2] ? MULT[m[2].toLowerCase()] : unit);
  }
  function range(s, unit) {
    s = s.trim();
    if (s === '') return null;
    var i = s.indexOf('..');
    if (i < 0) { var v = num(s, unit); return isNaN(v) ? false : {min: v, max: Infinity}; }
    var lo = s.slice(0, i).trim(), hi = s.slice(i + 2).trim();
    if (lo === '' && hi === '') return false;
    var r = {min: lo === '' ? -Infinity : num(lo, unit), max: hi === '' ? Infinity : num(hi, unit)};
    return isNaN(r.min) || isNaN(r.max) || r.min > r.max ? false : r;
  }

  function setup(bar) {
    var table = document.getElementById(bar.getAttribute('data-table'));
    if (!table) return;
    var rows = Array.prototype.slice.call(table.querySelectorAll('tr[data-row]'));
    var fields = Array.prototype.slice.call(bar.querySelectorAll('[data-filter]'));
    var count = bar.querySelector('.fcount');
    var cols = (table.querySelector('tr') || {cells: [1]}).cells.length;
    var empty = document.createElement('tr');
    empty.className = 'fempty';
    empty.innerHTML = '<td class="muted" colspan="' + cols + '">Nessun elemento corrisponde ai filtri.</td>';
    var params = new URLSearchParams(location.search);

    function key(f) { return 'f_' + f.getAttribute('data-filter'); }
    function checks(f) { return Array.prototype.slice.call(f.querySelectorAll('input[type=checkbox]')); }
    function summary(f) {
      var on = checks(f).filter(function (c) { return c.checked; });
      var s = f.querySelector('summary .fval');
      s.textContent = on.length ? on.map(function (c) { return c.parentNode.textContent.trim(); }).join(', ') : 'tutti';
      f.classList.toggle('active', on.length > 0);
    }

    // valori iniziali dall'indirizzo
    fields.forEach(function (f) {
      var v = params.get(key(f));
      if (v === null) return;
      if (f.getAttribute('data-type') === 'multi') {
        var set = v.split(',');
        checks(f).forEach(function (c) { c.checked = set.indexOf(c.value) >= 0; });
      } else {
        f.value = v;
      }
    });

    function apply() {
      var tests = [], url = new URLSearchParams(location.search);
      fields.forEach(function (f) {
        var k = f.getAttribute('data-filter'), t = f.getAttribute('data-type'), attr = 'data-f-' + k, v = '';
        if (t === 'multi') {
          summary(f);
          var set = checks(f).filter(function (c) { return c.checked; }).map(function (c) { return c.value; });
          v = set.join(',');
          if (set.length) tests.push(function (r) {
            return (r.getAttribute(attr) || '').split('|').some(function (x) { return set.indexOf(x) >= 0; });
          });
        } else if (t === 'range') {
          v = f.value.trim();
          var rg = range(v, parseFloat(f.getAttribute('data-unit') || '1'));
          f.classList.toggle('fbad', rg === false);
          if (rg) tests.push(function (r) {
            var x = parseFloat(r.getAttribute(attr));
            return !isNaN(x) && x >= rg.min && x <= rg.max;
          });
        } else {
          v = f.value.trim();
          var words = v.toLowerCase().split(',').map(function (w) { return w.trim(); }).filter(Boolean);
          if (words.length) tests.push(function (r) {
            var x = (r.getAttribute(attr) || '').toLowerCase();
            return words.some(function (w) { return x.indexOf(w) >= 0; });
          });
        }
        if (v !== '') url.set(key(f), v); else url.delete(key(f));
      });
      var shown = 0;
      rows.forEach(function (r) {
        var ok = tests.every(function (fn) { return fn(r); });
        r.hidden = !ok;
        if (ok) shown++;
      });
      if (count) count.textContent = tests.length ? shown + ' di ' + rows.length : rows.length + ' in tutto';
      if (shown === 0 && rows.length) { if (!empty.parentNode) rows[rows.length - 1].parentNode.appendChild(empty); }
      else if (empty.parentNode) empty.parentNode.removeChild(empty);
      var q = url.toString();
      history.replaceState(null, '', location.pathname + (q ? '?' + q : '') + location.hash);
    }

    bar.addEventListener('input', apply);
    bar.addEventListener('change', apply);
    var reset = bar.querySelector('.freset');
    if (reset) reset.addEventListener('click', function () {
      fields.forEach(function (f) {
        if (f.getAttribute('data-type') === 'multi') checks(f).forEach(function (c) { c.checked = false; });
        else f.value = '';
      });
      apply();
    });
    apply();
  }

  // un solo menu a tendina aperto alla volta; clic fuori = chiude
  document.addEventListener('click', function (e) {
    document.querySelectorAll('.filters details[open]').forEach(function (d) {
      if (!d.contains(e.target)) d.removeAttribute('open');
    });
  });
  document.querySelectorAll('.filters[data-table]').forEach(setup);
})();
