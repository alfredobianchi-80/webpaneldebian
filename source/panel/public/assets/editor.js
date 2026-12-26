/* Server Panel - editor dei file di testo del file manager (CodeMirror 5, in assets/codemirror)
 * Lo stesso riquadro sta nella pagina della cartella oppure, disancorato, in una scheda propria
 * (/files/edit). Disancorando, il testo non salvato passa alla nuova scheda tramite window.fmHandoff. */
(function () {
  'use strict';
  var root = document.getElementById('fm-editor');
  if (!root) return;
  var own = root.classList.contains('fm-own'), E = root.getAttribute('data-e'), P = root.getAttribute('data-p');
  var name = root.querySelector('.fm-ed-name'), msg = root.querySelector('.fm-ed-msg'), box = root.querySelector('.fm-ed-box'), info = root.querySelector('.fm-ed-info');
  var cm = null, file = null, busy = false, seq = 0;   // file: {n, sha, rw, enc, bom, eol, mixed, size, mtime}
  var EOL = {lf: '\n', crlf: '\r\n', cr: '\r'};
  function btn(k) { return root.querySelector('[data-ed=' + k + ']'); }
  function decode(s) { try { return decodeURIComponent(s); } catch (e) { return s; } }
  function say(t, bad) { msg.textContent = t; msg.hidden = !t; msg.classList.toggle('fm-ko', !!bad); }

  // ---------------------------------------------------------- sintassi ----
  CodeMirror.defineSimpleMode('apache', {
    start: [
      {regex: /\s*#.*/, token: 'comment', sol: true},
      {regex: /(\s*)(<\/?)([\w]+)/, token: [null, 'tag', 'tag'], sol: true},
      {regex: />\s*$/, token: 'tag'},
      {regex: /(\s*)([A-Za-z][\w.]*)/, token: [null, 'keyword'], sol: true},
      {regex: /"(?:[^\\"]|\\.)*"?/, token: 'string'},
      {regex: /[%$]\{[^}]*\}|[%$]\d/, token: 'variable-2'},
      {regex: /\[[A-Z][^\]\s]*\]/, token: 'attribute'},
      {regex: /\b\d+\b/, token: 'number'},
      {regex: /[^\s"%$[\d>]+|./, token: null}
    ],
    meta: {lineComment: '#'}
  });
  var MODES = [
    [/\.(php\d?|phtml|inc)$/, 'application/x-httpd-php', 'PHP'], [/\.(html?|twig|tpl|vue)$/, 'text/html', 'HTML'],
    [/\.(xml|svg|xsl|xsd|rss|atom|plist)$/, 'application/xml', 'XML'], [/\.css$/, 'text/css', 'CSS'], [/\.scss$/, 'text/x-scss', 'SCSS'], [/\.less$/, 'text/x-less', 'LESS'],
    [/\.(json|map|webmanifest|jsonc)$|^composer\.lock$/, 'application/json', 'JSON'], [/\.(m?js|cjs|jsx)$/, 'text/javascript', 'JavaScript'], [/\.tsx?$/, 'text/typescript', 'TypeScript'],
    [/\.ya?ml$/, 'text/x-yaml', 'YAML'], [/\.(sh|bash|zsh|ksh)$|^\.(bash|zsh|profile)/, 'text/x-sh', 'Shell'], [/\.py$/, 'text/x-python', 'Python'],
    [/\.sql$/, 'text/x-mysql', 'SQL'], [/\.(md|markdown)$/, 'text/x-markdown', 'Markdown'], [/^(dockerfile|containerfile)|\.dockerfile$/, 'text/x-dockerfile', 'Dockerfile'],
    [/nginx.*\.conf$|\.nginx$/, 'text/x-nginx-conf', 'Nginx'], [/^\.htaccess$|(apache|httpd|vhost).*\.conf$/, 'apache', 'Apache'],
    [/\.toml$/, 'text/x-toml', 'TOML'], [/\.(ini|conf|cnf|cfg|properties|env|service|timer|editorconfig)$|^\.env|^\.(user\.ini|gitconfig|npmrc)$/, 'text/x-properties', 'Configurazione'],
    [/\.(diff|patch)$/, 'text/x-diff', 'Diff'], [/\.p[lm]$/, 'text/x-perl', 'Perl'], [/\.rb$|^(gemfile|rakefile)$/, 'text/x-ruby', 'Ruby'], [/\.go$/, 'text/x-go', 'Go'], [/\.lua$/, 'text/x-lua', 'Lua'],
    [/\.(c|h)$/, 'text/x-csrc', 'C'], [/\.(cpp|cc|hpp)$/, 'text/x-c++src', 'C++'], [/\.java$/, 'text/x-java', 'Java'], [/\.cs$/, 'text/x-csharp', 'C#']
  ];
  var PHRASES = {'Search:': 'Cerca:', '(Use /re/ syntax for regexp search)': '(/testo/ per un\'espressione regolare)', 'Replace?': 'Sostituire?', 'Replace:': 'Sostituisci:', 'Replace all:': 'Sostituisci tutto:',
    'With:': 'Con:', 'Yes': 'Sì', 'No': 'No', 'All': 'Tutti', 'Stop': 'Fine', 'Replace with:': 'Sostituisci con:'};
  function modeFor(n, text) {
    n = n.toLowerCase();
    for (var i = 0; i < MODES.length; i++) if (MODES[i][0].test(n)) return MODES[i];
    var first = text.slice(0, 200).split('\n')[0];   // senza estensione: decide la prima riga
    if (/^#!.*\b(ba|z|k|da)?sh\b/.test(first)) return [0, 'text/x-sh', 'Shell'];
    if (/^#!.*python/.test(first)) return [0, 'text/x-python', 'Python'];
    if (/^#!.*node/.test(first)) return [0, 'text/javascript', 'JavaScript'];
    if (/^#!.*perl/.test(first)) return [0, 'text/x-perl', 'Perl'];
    if (/^<\?php|^#!.*php/.test(first)) return [0, 'application/x-httpd-php', 'PHP'];
    if (/^<\?xml/.test(first)) return [0, 'application/xml', 'XML'];
    return [0, null, 'Testo semplice'];
  }

  // --------------------------------------------------- apertura, chiusura ----
  function dirty() { return !!(cm && file && file.rw && (file.moved || !cm.isClean())); }
  function title() {
    name.textContent = (dirty() ? '● ' : '') + decode(file.n);
    if (own) document.title = (dirty() ? '● ' : '') + decode(file.n) + ' · Server Panel';
    if (btn('save')) btn('save').disabled = busy || !file.rw;
  }
  function show(f, text) {
    file = f;
    var m = modeFor(decode(f.n), text);
    box.textContent = '';
    cm = CodeMirror(box, {phrases: PHRASES, value: text, mode: m[1], lineNumbers: true, readOnly: !f.rw, matchBrackets: true, styleActiveLine: f.rw, indentUnit: 4, tabSize: 4,
      extraKeys: {'Ctrl-S': quick, 'Cmd-S': quick, Tab: function (c) { if (c.somethingSelected()) c.indentSelection('add'); else c.replaceSelection(c.getOption('indentWithTabs') ? '\t' : '    ', 'end'); }}});
    if (/^\t/m.test(text)) { cm.setOption('indentWithTabs', true); }
    if (/\.ya?ml$/i.test(f.n)) { cm.setOption('indentUnit', 2); cm.setOption('extraKeys', Object.assign({}, cm.getOption('extraKeys'), {Tab: function (c) { if (c.somethingSelected()) c.indentSelection('add'); else c.replaceSelection('  ', 'end'); }})); }
    cm.on('change', title);
    root.classList.toggle('fm-ro-text', !f.rw);
    info.textContent = [m[2], f.enc === 'latin1' ? 'ISO-8859-1' : 'UTF-8' + (f.bom ? ' con BOM' : ''), {lf: 'righe LF (Linux)', crlf: 'righe CRLF (Windows)', cr: 'righe CR'}[f.eol],
      'modificato il ' + f.mtime, f.rw ? 'Ctrl+S salva senza chiudere, Ctrl+F cerca' : 'sola lettura'].join(' · ');
    say(f.rw && f.mixed ? 'Il file ha fine riga di tipi diversi: salvando diventano tutti ' + f.eol.toUpperCase() + '.' : '');
    title(); cm.refresh(); cm.focus();
  }
  function load(n) {
    if (dirty() && !confirm('Le modifiche a ' + decode(file.n) + ' non sono salvate: abbandonarle?')) return;
    var my = ++seq;
    cm = null; file = null; box.textContent = ''; info.textContent = ''; say('Apertura in corso…');
    root.hidden = false; name.textContent = decode(n);
    ['save', 'detach'].forEach(function (k) { if (btn(k)) btn(k).disabled = true; });
    if (!own) root.scrollIntoView({block: 'start'});
    fetch('/files/text?e=' + encodeURIComponent(E) + '&p=' + P + '&n=' + n, {credentials: 'same-origin'})
      .then(function (r) { return r.json(); }, function () { throw new Error('rete'); })
      .then(function (d) {
        if (my !== seq) return;
        if (!d.ok) {   // per esempio un'immagine: si può comunque scaricare
          say(d.msg + '. ', true);
          var a = document.createElement('a');
          a.href = '/files/get?e=' + encodeURIComponent(E) + '&p=' + P + '&n=' + n; a.textContent = 'Scarica il file';
          msg.appendChild(a);
          return;
        }
        var text = d.text; delete d.text; d.n = n;
        show(d, text);
        if (btn('detach')) btn('detach').disabled = false;
      })
      .catch(function () { if (my === seq) say('File non disponibile: la sessione potrebbe essere scaduta, ricarica la pagina.', true); });
  }
  function shut() { seq++; cm = null; file = null; box.textContent = ''; root.hidden = true; }
  function leave() {   // scheda propria: si chiude; se il browser non lo permette si torna alla cartella
    window.close();
    setTimeout(function () { location.href = root.getAttribute('data-back'); }, 300);
  }
  function close() {
    if (busy || (dirty() && !confirm('Le modifiche non sono salvate: chiudere lo stesso?'))) return;
    shut();
    if (own) leave();
  }

  // ------------------------------------------------------- salvataggio ----
  function save(andClose, force) {
    if (busy || !file || !file.rw || !btn('save')) return;
    busy = true; say('Salvataggio in corso…'); title();
    cm.setOption('readOnly', true);
    var f = file, d = new FormData(), gen = cm.changeGeneration(true);
    // Il testo viaggia come file: nei campi normali il browser cambierebbe i fine riga
    d.append('data', new Blob([cm.getValue(EOL[f.eol])]), 'testo');
    d.append('_csrf', root.querySelector('input[name=_csrf]').value);
    d.append('e', E); d.append('p', P); d.append('n', f.n); d.append('sha', force ? 'force' : f.sha);
    d.append('enc', f.enc); d.append('bom', f.bom ? '1' : '0'); d.append('close', andClose ? '1' : '0');
    function end() { busy = false; if (cm) cm.setOption('readOnly', false); if (file) title(); }
    fetch('/files/save', {method: 'POST', body: d, credentials: 'same-origin'})
      .then(function (r) { return r.json(); })
      .then(function (r) {
        if (r.conflict) {
          end(); say(r.msg + '.', true);
          if (confirm('Il file sul server è cambiato dopo che l\'hai aperto (per esempio via FTP). Sovrascriverlo con il tuo testo?')) save(andClose, true);
          return;
        }
        if (!r.ok) { end(); say(r.msg, true); return; }
        f.sha = r.sha; f.moved = false; f.mixed = false;
        cm.markClean(gen);
        end();
        if (!andClose) { say('Salvato alle ' + new Date().toLocaleTimeString('it-IT') + '.'); return; }
        shut();
        if (!own) { location.reload(); return; }
        try { if (window.opener && window.opener.fmEditor) window.opener.fmEditor.refresh(); } catch (e) { /* la pagina di partenza non c'è più */ }
        leave();
      })
      .catch(function () { end(); say('Salvataggio non riuscito: connessione interrotta o sessione scaduta. Il testo è ancora qui: copialo prima di ricaricare la pagina.', true); });
  }
  function quick() { save(false); }

  // --------------------------------------------------- scheda separata ----
  function detach() {
    if (!file || busy) return;
    var key = 'k' + Date.now(), n = file.n;
    window.fmHandoff = window.fmHandoff || {};
    window.fmHandoff[key] = {file: Object.assign({}, file, {moved: dirty()}), text: cm.getValue(), done: shut};
    var w = window.open('/files/edit?e=' + encodeURIComponent(E) + '&p=' + P + '&n=' + n + '#' + key, '_blank');
    if (!w) { delete window.fmHandoff[key]; say('Il browser ha bloccato la nuova scheda: consenti i popup per questo indirizzo.', true); }
  }

  if (btn('save')) btn('save').addEventListener('click', function () { save(true); });
  if (btn('detach')) btn('detach').addEventListener('click', detach);
  btn('close').addEventListener('click', close);
  window.addEventListener('beforeunload', function (e) { if (busy || dirty()) e.preventDefault(); });
  window.fmEditor = {
    open: load,
    // Dopo un salvataggio nella scheda separata: aggiorna l'elenco, se qui non c'è altro in corso
    refresh: function () { if (root.hidden && !document.querySelector('.fm-panel:not([hidden])')) location.reload(); }
  };
  if (own) {
    var given = null, k = location.hash.slice(1);
    try { given = k && window.opener && window.opener.fmHandoff && window.opener.fmHandoff[k]; } catch (e) { /* altra origine */ }
    if (given) {
      history.replaceState(null, '', location.pathname + location.search);
      delete window.opener.fmHandoff[k];
      show(Object.assign({}, given.file), String(given.text));
      given.done();
    } else load(root.getAttribute('data-n'));
  }
})();
