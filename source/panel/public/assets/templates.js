/* Server Panel - template delle app Docker: scelta in «Nuova app» e selezione nell'elenco */
(function () {
  'use strict';
  var sel = document.getElementById('dk-tpl'), area = document.getElementById('dk-compose');
  if (sel && area) {
    var last = '', prev = '';   // ultimo testo inserito da un template, scelta precedente
    sel.addEventListener('change', function () {
      var id = sel.value;
      if (area.value.trim() !== '' && area.value !== last
        && !confirm(id ? 'Sostituire il file compose già scritto con quello del template?' : 'Svuotare il file compose? Il testo che hai scritto o modificato andrà perso.')) { sel.value = prev; return; }
      if (!id) { area.value = last = prev = ''; area.classList.remove('invalid'); return; }   // campo come all'inizio: vuoto, con l'esempio
      fetch('/docker/templates/compose?id=' + encodeURIComponent(id), {credentials: 'same-origin'})
        .then(function (r) { return r.json(); })
        .then(function (d) {
          if (!d.ok) throw new Error();
          if (sel.value !== id) return;
          area.value = d.compose; last = area.value; prev = id; area.classList.remove('invalid');
        })
        .catch(function () { sel.value = prev; alert('Template non disponibile: ricarica la pagina.'); });
    });
  }

  var root = document.getElementById('tp'), table = document.getElementById('tp-table');
  if (!root || !table) return;
  var count = root.querySelector('.fm-count'), del = document.getElementById('tp-del');
  function radios() { return Array.prototype.slice.call(table.querySelectorAll('.tp-sel')); }
  function update() {
    var on = null;
    radios().forEach(function (r) {
      var tr = r.closest('tr');
      if (tr.hidden) r.checked = false;   // nascosto dai filtri: non resta selezionato
      if (r.checked) on = r;
      tr.classList.toggle('fm-on', r.checked);
    });
    count.textContent = on ? on.getAttribute('data-name') : 'Nessun template selezionato';
    root.querySelectorAll('button[data-tpl]').forEach(function (b) { b.disabled = !on; b.form.elements.id.value = on ? on.value : ''; });
    if (on) del.setAttribute('data-confirm', 'Eliminare il template ' + on.getAttribute('data-name') + '?');
  }
  table.addEventListener('click', function (e) {
    var tr = e.target.closest('tr[data-row]');
    if (tr) { tr.querySelector('.tp-sel').checked = true; update(); }
  });
  table.addEventListener('change', update);
  root.querySelector('.filters').addEventListener('input', function () { setTimeout(update, 0); });
  root.querySelector('.filters').addEventListener('click', function () { setTimeout(update, 0); });
  window.addEventListener('pageshow', update);
  update();
})();
