<?php
/** Server Panel - impaginazione comune */
declare(strict_types=1);

/** Versione del pannello (file VERSION accanto ad app/) */
function panel_version(): string {
    static $v = null;
    if ($v === null) {
        $v = trim((string)@file_get_contents(dirname(__DIR__) . '/VERSION'));
        if (!preg_match('/^\d+\.\d+\.\d+$/', $v)) $v = '?';
    }
    return $v;
}

/** $breadcrumb: [etichetta => indirizzo] oppure HTML già pronto */
function page(string $title, string $body, array|string $breadcrumb = []): void {
    $mods = $GLOBALS['modules'] ?? [];
    $active = $GLOBALS['active_module'] ?? '';
    $user = current_user();
    $nav = '';
    if ($user && !password_pending()) {
        foreach ($mods as $m) {
            if (!in_menu($m)) continue;
            $cls = $m['id'] === $active ? ' class="active"' : '';
            $nav .= '<a href="' . h($m['path'] ?? '/' . $m['id']) . '"' . $cls . '>' . h($m['title']) . '</a>';
        }
    }
    $flash = '';
    foreach (take_flash() as $f) {
        $flash .= '<div class="flash ' . h($f['type']) . '"><strong>' . h($f['msg']) . '</strong>';
        if ($f['detail'] !== '') $flash .= '<details><summary>Dettagli</summary><pre>' . h($f['detail']) . '</pre></details>';
        $flash .= '</div>';
    }
    $crumbs = is_string($breadcrumb) ? $breadcrumb : '';
    if (is_array($breadcrumb) && $breadcrumb) {
        $parts = [];
        foreach ($breadcrumb as $label => $href) $parts[] = $href ? '<a href="' . h($href) . '">' . h($label) . '</a>' : h($label);
        $crumbs = '<nav class="crumbs">' . implode(' / ', $parts) . '</nav>';
    }
    $host = h(gethostname());
    $version = h(panel_version());
    $title = h($title);          // sempre testo semplice nel titolo e nell'intestazione
    $nonce = csp_nonce();
    $userbox = $user ? '<a class="who" href="/profile" title="Il tuo profilo">' . h($user) . '</a><form method="post" action="/logout" class="inline">'
        . csrf_field() . '<button class="link">Esci</button></form>' : '';
    header('Content-Type: text/html; charset=utf-8');
    echo <<<HTML
<!doctype html>
<html lang="it">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{$title} · Server Panel</title>
<link rel="stylesheet" href="/assets/style.css?v={$version}">
</head>
<body>
<header class="top">
  <a class="brand" href="/">Server Panel <span class="version">v{$version}</span> <small>{$host}</small></a>
  <nav class="menu">{$nav}</nav>
  <div class="user">{$userbox}</div>
</header>
<main>
{$crumbs}
<h1>{$title}</h1>
{$flash}
{$body}
</main>
<script nonce="{$nonce}">
// Moduli con data-validate: controlla i campi prima dell'invio e li elenca tutti
function formCheck(f) {
  var errs = [], first = null;
  f.querySelectorAll('[data-required-with]').forEach(function (el) {
    var c = f.elements[el.getAttribute('data-required-with')];
    el.required = !!(c && c.checked);
  });
  Array.prototype.forEach.call(f.elements, function (el) {
    el.classList.remove('invalid');
    if (!el.willValidate || el.checkValidity()) return;
    var l = el.closest('label'), name = el.getAttribute('data-label') || (l && l.firstChild ? l.firstChild.textContent.trim() : el.name);
    errs.push(name + ': ' + (el.validity.valueMissing ? 'campo obbligatorio' : (el.getAttribute('data-hint') || el.validationMessage)));
    el.classList.add('invalid');
    if (!first) first = el;
  });
  var box = f.querySelector('.form-errors');
  if (!errs.length) { if (box) box.remove(); return true; }
  if (!box) { box = document.createElement('div'); box.className = 'flash error form-errors'; f.insertBefore(box, f.firstChild); }
  box.innerHTML = '<strong>Controlla i campi indicati:</strong><ul></ul>';
  errs.forEach(function (t) { var li = document.createElement('li'); li.textContent = t; box.querySelector('ul').appendChild(li); });
  box.scrollIntoView({block: 'nearest'});
  first.focus();
  return false;
}
document.addEventListener('input', function (e) { if (e.target.classList) e.target.classList.remove('invalid'); });
document.addEventListener('submit', function (e) {
  if (e.target.hasAttribute('data-validate') && !formCheck(e.target)) { e.preventDefault(); return; }
  var m = e.target.getAttribute('data-confirm');
  if (m && !confirm(m)) { e.preventDefault(); return; }
  var b = e.target.querySelector('button[type=submit],button:not([type])');
  if (b && e.target.hasAttribute('data-busy')) { b.disabled = true; b.textContent = 'Attendere…'; }
});
// Pulsante "Svuota valori": svuota i campi di testo del suo modulo
document.addEventListener('click', function (e) {
  var b = e.target.closest('button[data-clear]');
  if (!b || !b.form) return;
  b.form.querySelectorAll('input[type=text],input[type=password],input:not([type]),textarea').forEach(function (f) { f.value = ''; f.classList.remove('invalid'); });
  // caselle e menu tornano al valore iniziale indicato da data-default (altrimenti vuoti / prima voce)
  b.form.querySelectorAll('input[type=checkbox]').forEach(function (f) { f.checked = f.hasAttribute('data-default'); });
  b.form.querySelectorAll('select').forEach(function (f) { f.selectedIndex = Math.max(0, Array.prototype.findIndex.call(f.options, function (o) { return o.hasAttribute('data-default'); })); });
  var box = b.form.querySelector('.form-errors'); if (box) box.remove();
  var first = b.form.querySelector('input:not([type=hidden]),textarea');
  if (first) first.focus();
});
</script>
<script src="/assets/filters.js?v={$version}"></script>
<script src="/assets/files.js?v={$version}"></script>
</body>
</html>
HTML;
}

/** Badge colorato sì/no */
function badge(bool $on, string $yes = 'attivo', string $no = 'sospeso'): string {
    return $on ? '<span class="badge ok">' . h($yes) . '</span>' : '<span class="badge off">' . h($no) . '</span>';
}

/**
 * Barra di riempimento (0-100); rossa dal 90%. È un <progress> e non un elemento con
 * style="width": gli stili nella pagina sono bloccati dalla Content-Security-Policy.
 */
function usage_bar(int|float $pct): string {
    $p = (int)max(0, min(100, round($pct)));
    return '<progress class="bar' . ($p >= 90 ? ' full' : '') . '" max="100" value="' . $p . '">' . $p . '%</progress>';
}

/** Piccolo form POST con un solo pulsante; vuoto se l'utente non può eseguire l'azione */
function button_form(string $action, array $fields, string $label, string $class = '', string $confirm = ''): string {
    if (!can_do($action)) return '';
    $html = '<form method="post" action="' . h($action) . '" class="inline"'
          . ($confirm !== '' ? ' data-confirm="' . h($confirm) . '"' : '') . ' data-busy>' . csrf_field();
    foreach ($fields as $k => $v) $html .= '<input type="hidden" name="' . h($k) . '" value="' . h($v) . '">';
    return $html . '<button class="btn ' . h($class) . '">' . h($label) . '</button></form>';
}

/** Script in assets/ usato solo da alcune pagine; la versione evita che dopo un aggiornamento resti quello vecchio */
function asset_script(string $file): string { return '<script src="/assets/' . h($file . '?v=' . panel_version()) . '"></script>'; }

/**
 * Barra dei filtri di un elenco (vedi assets/filters.js).
 * $defs: ['key' => 'dominio', 'label' => 'Dominio', 'type' => 'text|multi|range',
 *         'options' => [valore => etichetta] (multi), 'unit' => byte per unità (range), 'placeholder' => '...']
 */
function filter_bar(string $table, array $defs): string {
    $html = '<div class="filters" data-table="' . h($table) . '">';
    foreach ($defs as $d) {
        $k = h($d['key']); $label = h($d['label']);
        if ($d['type'] === 'multi') {
            $opts = '';
            foreach ($d['options'] as $v => $l) $opts .= '<label><input type="checkbox" value="' . h((string)$v) . '"> ' . h((string)$l) . '</label>';
            $html .= '<details class="fdrop" data-filter="' . $k . '" data-type="multi"><summary>' . $label
                . '<span class="fbox"><span class="fval">tutti</span></span></summary><div class="fopts">'
                . ($opts ?: '<span class="muted">nessun valore</span>') . '</div></details>';
        } elseif ($d['type'] === 'range') {
            $html .= '<label>' . $label . ' <input class="range" data-filter="' . $k . '" data-type="range" data-unit="' . h((string)($d['unit'] ?? 1)) . '"'
                . ' placeholder="' . h($d['placeholder'] ?? 'es. 10..20') . '" title="da..a: 10..20, ..20 (fino a 20), 10.. (da 10 in su); suffissi K, M, G"'
                . ' autocomplete="off" spellcheck="false"></label>';
        } else {
            $html .= '<label>' . $label . ' <input data-filter="' . $k . '" data-type="text" placeholder="' . h($d['placeholder'] ?? 'contiene…') . '"'
                . ' title="più valori separati da virgola" autocomplete="off" spellcheck="false"></label>';
        }
    }
    return $html . '<div class="fend"><span class="fcount"></span><button type="button" class="btn small freset">Azzera filtri</button></div></div>';
}

/** Attributi di una riga filtrabile: chiave => valore (array = più valori) */
function filter_row(array $vals): string {
    $a = ' data-row';
    foreach ($vals as $k => $v) $a .= ' data-f-' . h($k) . '="' . h(is_array($v) ? implode('|', $v) : (string)$v) . '"';
    return $a;
}

/** Opzioni di un filtro a scelta multipla dai valori presenti nelle righe (ordinate) */
function filter_options(array $values, ?array $labels = null): array {
    $out = [];
    foreach ($values as $v) foreach ((array)$v as $x) if ($x !== '') $out[$x] = $labels[$x] ?? $x;
    if ($labels !== null) {   // ordine delle etichette date, poi gli altri
        $sorted = array_intersect_key($labels, $out) + $out;
        return $sorted;
    }
    natcasesort($out);
    return $out;
}

