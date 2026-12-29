/* Server Panel - file manager: ordinamento, selezione, spostamento, caricamento a blocchi
 * I nomi dei file viaggiano sempre codificati (encodeURIComponent), nel valore delle caselle. */
(function () {
  'use strict';
  var root = document.getElementById('fm');
  if (!root) return;
  var table = document.getElementById('fm-table');
  function all(sel, el) { return Array.prototype.slice.call((el || root).querySelectorAll(sel)); }
  function rows() { return all('tr[data-row]', table); }

  // ------------------------------------------------------- ordinamento ----
  // Cartelle sempre prima; l'ultimo ordine scelto vale anche nelle altre cartelle
  var NUM = {dim: 1, data: 1}, coll = new Intl.Collator('it', {numeric: true, sensitivity: 'base'});
  var KEY = 'fm-sort', cur = {k: 'nome', d: 'asc'};
  function sortBy(k, d, save) {
    cur = {k: k, d: d};
    var a = 'data-s-' + k, s = d === 'desc' ? -1 : 1;
    var list = rows().map(function (r) {
      var v = r.getAttribute(a);
      return {r: r, dir: r.getAttribute('data-dir') === '1' ? 0 : 1, v: NUM[k] ? parseFloat(v) : v, n: r.getAttribute('data-s-nome')};
    });
    list.sort(function (x, y) {
      return (x.dir - y.dir) || s * (NUM[k] ? x.v - y.v : coll.compare(x.v, y.v)) || coll.compare(x.n, y.n);
    });
    if (list.length) {
      var body = list[0].r.parentNode, frag = document.createDocumentFragment();
      list.forEach(function (o) { frag.appendChild(o.r); });
      body.appendChild(frag);
    }
    all('.fm-sort').forEach(function (b) {
      var on = b.getAttribute('data-sort') === k;
      b.parentNode.setAttribute('aria-sort', on ? (d === 'desc' ? 'descending' : 'ascending') : 'none');
    });
    if (save) {
      var q = new URLSearchParams(location.search);
      q.set('ordina', k); q.set('verso', d);
      history.replaceState(null, '', location.pathname + '?' + q.toString() + location.hash);
      try { sessionStorage.setItem(KEY, k + ' ' + d); } catch (e) { /* non disponibile */ }
    }
  }
  all('.fm-sort').forEach(function (b) {
    b.addEventListener('click', function () {
      var k = b.getAttribute('data-sort');
      sortBy(k, cur.k === k && cur.d === 'asc' ? 'desc' : 'asc', true);
    });
  });
  (function () {
    var q = new URLSearchParams(location.search), k = q.get('ordina'), d = q.get('verso');
    if (!k) { try { var p = (sessionStorage.getItem(KEY) || '').split(' '); k = p[0]; d = p[1]; } catch (e) { /* non disponibile */ } }
    if (!k || !root.querySelector('.fm-sort[data-sort="' + String(k).replace(/[^a-z]/g, '') + '"]')) k = 'nome';
    sortBy(k, d === 'desc' ? 'desc' : 'asc', false);
  })();

  // --------------------------------------------------------- selezione ----
  var boxAll = document.getElementById('fm-all'), count = root.querySelector('.fm-count');
  function boxes() { return all('.fm-sel', table); }
  function selected() { return boxes().filter(function (c) { return c.checked; }); }
  function update() {
    if (!count) return;   // sola lettura: nessuna barra delle azioni
    // Una riga nascosta dai filtri non resta selezionata: si agisce solo su ciò che si vede
    var vis = boxes().filter(function (c) { if (c.closest('tr').hidden) { c.checked = false; return false; } return true; });
    var sel = selected(), prot = sel.some(function (c) { return c.hasAttribute('data-prot'); });
    boxAll.checked = vis.length > 0 && sel.length === vis.length;
    boxAll.indeterminate = sel.length > 0 && sel.length < vis.length;
    boxes().forEach(function (c) { c.closest('tr').classList.toggle('fm-on', c.checked); });
    count.textContent = sel.length === 0 ? 'Nessun elemento selezionato' : sel.length === 1 ? '1 elemento selezionato' : sel.length + ' elementi selezionati';
    all('[data-need]').forEach(function (b) {
      var ok = b.getAttribute('data-need') === 'one' ? sel.length === 1 : sel.length > 0;
      if (b.hasAttribute('data-edit') && prot) ok = false;
      var only = b.getAttribute('data-only');
      if (ok && only === 'file') ok = sel[0].closest('tr').getAttribute('data-dir') === '0';
      if (ok && only === 'archive') ok = sel[0].closest('tr').getAttribute('data-dir') === '0' && isArchive(decode(sel[0].value), b);
      b.disabled = !ok;
      b.title = b.hasAttribute('data-edit') && prot ? 'compose.yaml si modifica solo dalla pagina dell\'app' : '';
    });
    var un = document.getElementById('fm-unpack'), ub = root.querySelector('[data-only=archive]');
    if (un && ub.disabled) un.hidden = true;
    if (sel.length === 0 || prot) ['fm-move', 'fm-rename'].forEach(function (id) { var p = document.getElementById(id); if (p) p.hidden = true; });
  }
  function isArchive(name, b) {
    name = name.toLowerCase();
    return b.getAttribute('data-archives').split(' ').some(function (x) { return name.length > x.length + 1 && name.slice(-x.length - 1) === '.' + x; });
  }
  boxAll.addEventListener('change', function () {
    boxes().forEach(function (c) { if (!c.closest('tr').hidden) c.checked = boxAll.checked; });
    update();
  });
  table.addEventListener('change', function (e) { if (e.target.classList.contains('fm-sel')) update(); });
  var bar = root.querySelector('.filters');
  if (bar) ['input', 'change', 'click'].forEach(function (t) { bar.addEventListener(t, function () { setTimeout(update, 0); }); });
  all('.fm-selform').forEach(function (f) {
    f.addEventListener('submit', function (e) {
      var s = selected().map(function (c) { return c.value; });
      if (!s.length) { e.preventDefault(); return; }
      f.elements.sel.value = JSON.stringify(s);
    });
  });

  // ---------------------------------------------------------- pannelli ----
  all('[data-panel]').forEach(function (b) {
    b.addEventListener('click', function () {
      var p = document.getElementById(b.getAttribute('data-panel')), open = p.hidden;
      all('.fm-panel').forEach(function (x) { x.hidden = true; });
      p.hidden = !open;
      if (!open) return;
      if (p.id === 'fm-move') tree(startDir);
      if (p.id === 'fm-rename') { var n = p.querySelector('input[name=name]'); n.value = decode(selected()[0].value); n.focus(); n.select(); }
      if (p.id === 'fm-unpack') unpackPanel(p);
      if (p.id === 'fm-mkdir') p.querySelector('input[name=name]').focus();
    });
  });
  all('[data-close]').forEach(function (b) { b.addEventListener('click', function () { b.closest('.fm-panel').hidden = true; }); });
  function unpackPanel(p) {
    var name = decode(selected()[0].value), sub = p.querySelector('input[name=sub]');
    p.querySelector('.fm-unpack-name').textContent = name;
    sub.value = name.replace(/(\.tar)?\.[^.]+$/i, '');   // proposta: il nome dell'archivio
    unpackSub(p);
  }
  function unpackSub(p) {
    var on = p.querySelector('input[name=where][value=sub]').checked, sub = p.querySelector('input[name=sub]');
    p.querySelector('.fm-unpack-sub').hidden = !on; sub.required = on;
    if (on) sub.focus();
  }
  all('#fm-unpack input[name=where]').forEach(function (r) { r.addEventListener('change', function () { unpackSub(document.getElementById('fm-unpack')); }); });
  var unpackForm = document.querySelector('#fm-unpack form');
  if (unpackForm) unpackForm.addEventListener('submit', function () {
    var b = unpackForm.querySelector('.btn.primary');
    setTimeout(function () { b.disabled = true; b.textContent = 'Attendere…'; }, 0);
  });
  function decode(s) { try { return decodeURIComponent(s); } catch (e) { return s; } }

  // ------------------------------------------ scelta della destinazione ----
  var box = root.querySelector('.fm-tree'), startDir = [];
  if (box) startDir = (box.getAttribute('data-p') || '').split('%2F').filter(Boolean);
  function tree(parts) {
    var ul = box.querySelector('ul'), path = box.querySelector('.fm-tree-path');
    path.textContent = 'Destinazione: /' + parts.map(decode).join('/');
    document.querySelector('#fm-move input[name=dest]').value = parts.join('/');
    ul.textContent = '…';
    fetch('/files/dirs?e=' + encodeURIComponent(box.getAttribute('data-e')) + '&p=' + parts.join('%2F'), {credentials: 'same-origin'})
      .then(function (r) { return r.json(); })
      .then(function (d) {
        ul.textContent = '';
        if (parts.length) add('.. cartella superiore', parts.slice(0, -1));
        if (!d.ok) { var li = document.createElement('li'); li.textContent = d.msg; ul.appendChild(li); return; }
        // Le cartelle selezionate non possono contenere se stesse
        var skip = parts.join('/') === startDir.join('/') ? selected().map(function (c) { return c.value; }) : [];
        d.dirs.forEach(function (x) { if (skip.indexOf(x.n) < 0) add(x.l, parts.concat([x.n])); });
        if (!ul.children.length) { var l = document.createElement('li'); l.className = 'muted'; l.textContent = 'nessuna sottocartella'; ul.appendChild(l); }
      })
      .catch(function () { ul.textContent = 'Elenco non disponibile: ricarica la pagina.'; });
    function add(label, to) {
      var li = document.createElement('li'), b = document.createElement('button');
      b.type = 'button'; b.className = 'fm-name fm-dir'; b.textContent = label;
      b.addEventListener('click', function () { tree(to); });
      li.appendChild(b); ul.appendChild(li);
    }
  }

  // ------------------------------------------------------- caricamento ----
  var form = document.getElementById('fm-upform');
  if (form) {
    var CHUNK = parseInt(form.getAttribute('data-chunk'), 10), list = form.querySelector('.fm-progress'), input = form.querySelector('input[type=file]');
    var drop = form.querySelector('.fm-drop'), busy = false;
    ['dragover', 'dragleave', 'drop'].forEach(function (t) {
      drop.addEventListener(t, function (e) {
        e.preventDefault();
        drop.classList.toggle('fm-over', t === 'dragover');
        if (t === 'drop' && !busy && e.dataTransfer.files.length) input.files = e.dataTransfer.files;
      });
    });
    var send = function (fields, blob, onprog) {
      return new Promise(function (ok, ko) {
        var d = new FormData(), x = new XMLHttpRequest();
        ['_csrf', 'e', 'p', 'policy'].forEach(function (k) { d.append(k, form.elements[k].value); });
        Object.keys(fields).forEach(function (k) { d.append(k, fields[k]); });
        if (blob) d.append('data', blob, 'blocco');
        x.open('POST', '/files/upload');
        if (onprog) x.upload.addEventListener('progress', function (e) { onprog(e.loaded); });
        x.onload = function () {
          var r;
          try { r = JSON.parse(x.responseText); } catch (e) { ko(new Error('Risposta non valida: la sessione potrebbe essere scaduta, ricarica la pagina')); return; }
          if (r.ok) ok(r); else ko(new Error(r.msg));
        };
        x.onerror = function () { ko(new Error('Connessione interrotta')); };
        x.send(d);
      });
    };
    var newId = function () {
      return Array.prototype.map.call(crypto.getRandomValues(new Uint8Array(16)), function (b) { return ('0' + b.toString(16)).slice(-2); }).join('');
    };
    var one = async function (file, extract) {
      var li = document.createElement('li'), name = document.createElement('span'), st = document.createElement('small'), pb = document.createElement('progress');
      name.textContent = file.name; pb.max = file.size || 1; pb.value = 0; st.textContent = 'in attesa';
      li.appendChild(name); li.appendChild(pb); li.appendChild(st); list.appendChild(li);
      var zip = extract && /\.zip$/i.test(file.name);
      var f = {id: newId(), name: encodeURIComponent(file.name), size: file.size, extract: zip ? '1' : '0'}, started = false;
      var step = function (op, more) { return Object.assign({op: op}, f, more || {}); };
      try {
        var r = await send(step('start'));
        if (r.state !== 'skip') {
          started = true;
          for (var pos = 0; pos < file.size; pos += CHUNK) {
            var base = pos;
            await send(step('chunk', {pos: pos}), file.slice(pos, pos + CHUNK), function (n) {
              pb.value = Math.min(file.size, base + n);
              st.textContent = Math.floor(100 * pb.value / pb.max) + '%';
            });
          }
          st.textContent = zip ? 'estrazione in corso…' : 'salvataggio…';
          r = await send(step('finish'));
        }
        pb.value = pb.max; st.textContent = r.msg; li.className = r.state === 'skip' ? 'fm-skip' : 'fm-ok';
        return true;
      } catch (e) {
        st.textContent = e.message; li.className = 'fm-ko';
        if (started) send(step('abort')).catch(function () { /* i resti si eliminano da soli dopo un giorno */ });
        return false;
      }
    };
    form.addEventListener('submit', async function (e) {
      e.preventDefault();
      if (busy) return;
      var files = Array.prototype.slice.call(input.files), extract = form.elements.extract.checked, btn = form.querySelector('.btn.primary'), good = true;
      if (!files.length) return;
      busy = true; btn.disabled = true; btn.textContent = 'Attendere…'; list.textContent = '';
      for (var i = 0; i < files.length; i++) good = (await one(files[i], extract)) && good;
      busy = false; btn.disabled = false; btn.textContent = 'Carica';
      if (good) {
        try { await send({op: 'done'}); } catch (err) { /* il messaggio finale non è essenziale */ }
        location.reload();
      } else {
        var li = document.createElement('li'), b = document.createElement('button');
        b.type = 'button'; b.className = 'btn small'; b.textContent = 'Aggiorna l\'elenco';
        b.addEventListener('click', function () { location.reload(); });
        li.appendChild(b); list.appendChild(li);
      }
    });
    window.addEventListener('beforeunload', function (e) { if (busy) e.preventDefault(); });
  }

  // ----------------------------------------- dimensione delle cartelle ----
  var calc = all('.fm-calc', table), total = document.getElementById('fm-total');
  function sizeUrl(p) { return '/files/sizes?e=' + encodeURIComponent(total.getAttribute('data-e')) + '&p=' + p; }
  function setSize(s, v) {
    var td = s.parentNode, tr = td.closest('tr');
    td.textContent = v.t; td.title = v.b.toLocaleString('it-IT') + ' byte';
    tr.setAttribute('data-s-dim', v.b); tr.setAttribute('data-f-dim', v.b);
  }
  function resized() {   // ordine e filtri tengono conto delle dimensioni appena arrivate
    if (cur.k === 'dim') sortBy(cur.k, cur.d, false);
    if (bar) bar.dispatchEvent(new Event('change'));
  }
  function askSize(s) {   // calcolo non finito in tempo: si chiede per la singola cartella, con un limite più alto
    var b = document.createElement('button');
    b.type = 'button'; b.className = 'btn small'; b.textContent = 'Calcola'; b.title = 'Cartella con molti file: il calcolo può richiedere fino a un minuto';
    b.addEventListener('click', function () {
      var here = total.getAttribute('data-p');
      s.textContent = '…';
      fetch(sizeUrl((here ? here + '%2F' : '') + s.getAttribute('data-size')) + '&una=1', {credentials: 'same-origin'})
        .then(function (r) { return r.json(); })
        .then(function (d) { if (d.ok && d.total) { setSize(s, d.total); resized(); } else s.textContent = 'troppo grande'; })
        .catch(function () { s.textContent = '—'; });
    });
    s.textContent = ''; s.appendChild(b);
  }
  if (total) {
    fetch(sizeUrl(total.getAttribute('data-p')), {credentials: 'same-origin'})
      .then(function (r) { return r.json(); })
      .then(function (d) {
        if (!d.ok) throw new Error();
        calc.forEach(function (s) { var v = d.sizes[s.getAttribute('data-size')]; if (v) setSize(s, v); else askSize(s); });
        if (d.total) { total.textContent = 'Dimensione di questa cartella, sottocartelle comprese: ' + d.total.t + '.'; total.hidden = false; }
        resized();
      })
      .catch(function () { calc.forEach(function (s) { s.textContent = '—'; }); });
  }

  // Editor (editor.js). Clic sul nome = Apri; con Ctrl, Maiusc o il tasto centrale il collegamento apre una nuova scheda
  table.addEventListener('click', function (e) {
    var a = e.target.closest('a[data-open]');
    if (!a || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    window.fmEditor.open(a.getAttribute('data-open'));
  });
  var openBtn = document.getElementById('fm-open');
  if (openBtn) openBtn.addEventListener('click', function () { window.fmEditor.open(selected()[0].value); });

  update();
  window.addEventListener('pageshow', update);   // tornando indietro il browser ripristina le caselle
})();
