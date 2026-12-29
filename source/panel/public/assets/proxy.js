/* Server Panel - tipo di sito: mostra solo i campi del tipo scelto e gestisce le righe di server e regole */
(function () {
  'use strict';
  document.querySelectorAll('[data-kind-select]').forEach(function (sel) {
    var form = sel.form, help = form.querySelector('[data-kind-help]');
    function show() {
      var k = sel.value;
      form.querySelectorAll('[data-kinds]').forEach(function (el) {
        el.hidden = el.getAttribute('data-kinds').split(' ').indexOf(k) < 0;
      });
      // I campi nascosti non vanno controllati né inviati
      form.querySelectorAll('[data-kinds] input, [data-kinds] select').forEach(function (i) {
        if (i.hasAttribute('data-fixed')) return;
        i.disabled = !!i.closest('[data-kinds][hidden]');
      });
      if (help) help.textContent = sel.options[sel.selectedIndex].getAttribute('data-help');
      // un solo server nel tipo reverse
      form.querySelectorAll('[data-rows=srv] tr').forEach(function (tr, i) {
        var off = k === 'reverse' && i > 0;
        tr.hidden = off;
        if (off) tr.querySelectorAll('input').forEach(function (x) { x.disabled = true; });
      });
      number();
    }
    function number() {
      form.querySelectorAll('[data-rows]').forEach(function (t) {
        t.querySelectorAll('.ord').forEach(function (c, i) { c.textContent = (i + 1) + '.'; });
      });
    }
    form.querySelectorAll('[data-kinds] input[disabled]').forEach(function (i) { i.setAttribute('data-fixed', ''); });
    form.addEventListener('click', function (e) {
      var b = e.target.closest('button'), tr = b && b.closest('tr');
      if (!b) return;
      if (b.hasAttribute('data-clear')) setTimeout(show, 0);
      if (b.hasAttribute('data-add')) {
        var n = b.getAttribute('data-add');
        form.querySelector('[data-rows=' + n + '] tbody').appendChild(form.querySelector('template[data-row=' + n + ']').content.cloneNode(true));
        show();
        form.querySelector('[data-rows=' + n + '] tbody tr:last-child input').focus();
      } else if (b.hasAttribute('data-del')) {
        if (tr.parentNode.rows.length === 1 && tr.closest('[data-rows=srv]')) tr.querySelector('input').value = '';
        else tr.remove();
        show();
      } else if (b.hasAttribute('data-up') && tr.previousElementSibling) {
        tr.parentNode.insertBefore(tr, tr.previousElementSibling); show();
      }
    });
    sel.addEventListener('change', show);
    form.addEventListener('reset', function () { setTimeout(show, 0); });
    show();
  });
})();
