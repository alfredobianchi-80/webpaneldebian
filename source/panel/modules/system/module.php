<?php
/**
 * Modulo: Sistema, diviso in schede (?tab=...)
 *   dashboard   database di sistema, moduli mancanti dei siti
 *   apache      moduli Apache, parametri PHP
 *   updates     aggiornamento del pannello, da file zip, ultima operazione
 *   users       utenti e gruppi del pannello: la pagina è /users, nel modulo users
 */
declare(strict_types=1);

const SYS_RE_PKG = '/^(php[0-9]\.[0-9]+-[a-z0-9][a-z0-9.+-]{0,40}|libapache2-mod-[a-z0-9][a-z0-9.+-]{0,40})$/';

const SYS_TABS = ['dashboard' => 'Dashboard', 'apache' => 'Apache', 'updates' => 'Aggiornamenti', 'users' => 'Utenti pannello'];

/** A che cosa servono i moduli Apache più comuni */
const SYS_APACHE_DESC = [
    'access_compat' => 'vecchia sintassi Order/Allow/Deny', 'actions' => 'script CGI per tipo di file', 'alias' => 'percorsi fuori dalla radice e Redirect',
    'auth_basic' => 'accesso con utente e password', 'auth_digest' => 'accesso con password cifrata (digest)', 'authn_core' => 'base dell\'autenticazione',
    'authn_file' => 'utenti da file .htpasswd', 'authnz_ldap' => 'accesso con LDAP', 'authz_core' => 'regole Require', 'authz_groupfile' => 'gruppi da file',
    'authz_host' => 'accesso per indirizzo IP', 'authz_user' => 'accesso per utente', 'autoindex' => 'elenco dei file di una cartella',
    'brotli' => 'compressione Brotli', 'cache' => 'cache delle risposte', 'cache_disk' => 'cache su disco', 'cgi' => 'programmi CGI', 'cgid' => 'programmi CGI (mpm_event)',
    'dav' => 'WebDAV', 'dav_fs' => 'WebDAV su file', 'deflate' => 'compressione gzip', 'dir' => 'pagina iniziale (DirectoryIndex)', 'env' => 'variabili (SetEnv)',
    'expires' => 'scadenza della cache del browser', 'filter' => 'filtri sulle risposte', 'headers' => 'intestazioni HTTP', 'http2' => 'HTTP/2',
    'include' => 'Server Side Includes', 'info' => 'configurazione di Apache in una pagina', 'ldap' => 'connessioni LDAP', 'md' => 'certificati ACME gestiti da Apache',
    'mime' => 'tipi di file', 'mpm_event' => 'gestione dei processi (in uso)', 'mpm_prefork' => 'gestione dei processi per mod_php', 'mpm_worker' => 'gestione dei processi a thread',
    'negotiation' => 'scelta di lingua e formato (MultiViews)', 'proxy' => 'inoltro ad altri servizi', 'proxy_balancer' => 'bilanciamento tra più servizi',
    'proxy_fcgi' => 'collegamento a PHP-FPM', 'proxy_http' => 'inoltro HTTP (app Docker, porte locali)', 'proxy_wstunnel' => 'inoltro WebSocket',
    'ratelimit' => 'limite di velocità', 'remoteip' => 'IP reale dietro un proxy', 'reqtimeout' => 'tempo massimo per le richieste lente', 'rewrite' => 'riscrittura degli indirizzi',
    'setenvif' => 'variabili in base alla richiesta', 'socache_shmcb' => 'cache delle sessioni TLS', 'speling' => 'correzione degli indirizzi errati', 'ssl' => 'HTTPS',
    'status' => 'stato di Apache', 'substitute' => 'sostituzioni nel testo delle pagine', 'userdir' => 'pagine nelle cartelle degli utenti', 'vhost_alias' => 'siti da modello di cartelle',
];

/** Parametri PHP modificabili: nome => [etichetta, spiegazione] */
const SYS_PHP_PARAMS = [
    'memory_limit' => ['Memoria per richiesta', 'es. 256M, 1G'],
    'upload_max_filesize' => ['Dimensione massima di un file caricato', 'es. 64M'],
    'post_max_size' => ['Dimensione massima di un invio', 'almeno quanto il file caricato; es. 64M'],
    'max_file_uploads' => ['File per invio', 'da 1 a 1000'],
    'max_execution_time' => ['Tempo massimo di esecuzione (secondi)', '0 = nessun limite; Apache interrompe comunque le risposte ferme da 300 secondi'],
    'max_input_time' => ['Tempo massimo per ricevere i dati (secondi)', '-1 = come il tempo di esecuzione'],
    'max_input_vars' => ['Campi per invio', 'da 100 a 100000; i moduli molto grandi ne richiedono di più'],
    'session.gc_maxlifetime' => ['Durata delle sessioni inattive (secondi)', '1440 = 24 minuti'],
    'display_errors' => ['Mostra gli errori nella pagina', 'solo per prove: può rivelare dati riservati'],
    'date.timezone' => ['Fuso orario', 'es. Europe/Rome'],
];

function sys_tab_url(string $tab, string $anchor = ''): string { return ($tab === 'users' ? '/users' : '/system?tab=' . $tab) . ($anchor !== '' ? "#$anchor" : ''); }
function sys_tabs(string $cur): string {
    $h = '';
    foreach (SYS_TABS as $k => $l) if (can_route('GET ' . parse_url(sys_tab_url($k), PHP_URL_PATH))) $h .= '<a href="' . h(sys_tab_url($k)) . '"' . ($k === $cur ? ' class="active" aria-current="page"' : '') . '>' . h($l) . '</a>';
    return '<nav class="tabs page-tabs">' . $h . '</nav>';
}

function sys_bytes(int $b): string {
    foreach (['GB' => 1073741824, 'MB' => 1048576, 'KB' => 1024] as $u => $v) {
        if ($b >= $v) return number_format($b / $v, $b >= 10 * $v ? 0 : 1, ',', '.') . ' ' . $u;
    }
    return $b . ' B';
}

/** Ultima operazione lunga: ['name','start','args','state','rc','log'] oppure null */
function sys_job(): ?array {
    $r = helper(['job-status']);
    if (!$r['ok'] || trim($r['out']) === '') return null;
    [$head, $log] = array_pad(explode("\n", $r['out'], 2), 2, '');
    $c = explode("\t", $head);
    if (count($c) < 5) return null;
    return ['name' => $c[0], 'start' => (int)$c[1], 'args' => $c[2] === '-' ? '' : $c[2], 'state' => $c[3],
        'rc' => $c[4], 'log' => rtrim($log)];
}
function sys_job_label(array $j): string {
    return match ($j['name']) {
        'panel-update' => 'Aggiornamento del pannello',
        'pkg-install' => 'Installazione di ' . $j['args'],
        'source-apply' => 'Aggiornamento da file zip' . ($j['args'] !== '' ? ' (script ' . $j['args'] . ')' : ''),
        default => $j['name'],
    };
}
function sys_job_badge(array $j): string {
    if ($j['state'] === 'running') return '<span class="badge run">in corso</span>';
    return $j['rc'] === '0' ? '<span class="badge ok">completata</span>' : '<span class="badge err">non riuscita (codice ' . h($j['rc']) . ')</span>';
}

/** Avvia un'operazione lunga e torna alla sezione che ne mostra l'avanzamento */
function sys_job_start(string $label, array $args): never {
    $r = helper(array_merge(['job-start'], $args));
    audit($label, implode(' ', $args), $r['ok']);
    if ($r['ok']) flash('ok', "$label: avviata.", '');
    else flash('error', "$label: non avviata.", trim($r['err'] ?: $r['out']));
    redirect(sys_tab_url('updates', 'job'));
}

/** Scheda Aggiornamenti */
function sys_page_updates(): string {
    // ---------------------------------------------- aggiornamento del pannello
    $src = [];
    foreach (helper_rows(['sys', 'panel-source']) as $r) if (count($r) >= 2) $src[$r[0]] = $r[1];
    $installed = $src['installed_version'] ?? '-';
    $avail = $src['source_version'] ?? '-';
    $problem = ($src['problem'] ?? '-') !== '-' ? $src['problem'] : '';
    $newer = $avail !== '-' && $installed !== '-' && version_compare($avail, $installed, '>');
    $job = sys_job();
    $running = $job && $job['state'] === 'running';

    $cmd = '<h2>Aggiornamento del pannello</h2>
<dl><dt>Versione installata</dt><dd>' . h($installed) . '</dd>
<dt>Cartella di origine</dt><dd>' . (($src['source'] ?? '-') !== '-' ? '<code>' . h($src['source']) . '</code>' : '<span class="muted">non registrata</span>') . '</dd>
<dt>Versione nella cartella</dt><dd>' . h($avail) . ($newer ? ' <span class="badge ok">più recente</span>' : '') . '</dd></dl>' . only('/system/update', '
<p class="muted">Copia i nuovi file nella cartella di origine (la cartella <code>source</code>), poi premi il pulsante:
viene rilanciato <code>panel/install-panel.sh</code> da quella cartella. Durante l\'aggiornamento il pannello può non
rispondere per qualche secondo.</p>')
        . ($problem !== '' && !$running ? '<div class="flash warn"><strong>Aggiornamento non disponibile:</strong> ' . h($problem) . '</div>' : '')
        . ($problem === '' && !$running ? button_form('/system/update', [], $newer ? 'Aggiorna pannello alla ' . $avail : 'Reinstalla pannello', $newer ? 'primary' : '',
            'Rilanciare install-panel.sh da ' . ($src['source'] ?? '') . '?') : '');

    // ---------------------------------------------- aggiornamento da file zip
    // Mentre viene applicato, lo zip in attesa sta per essere cancellato: il riepilogo sarebbe incompleto
    $applying = $running && $job['name'] === 'source-apply';
    $sum = ['file' => [], 'step' => []];
    foreach ($applying ? [] : helper_rows(['sys', 'upload-summary']) as $r) {
        if ($r[0] === 'file' && count($r) >= 3) $sum['file'][] = [$r[1], $r[2]];
        elseif ($r[0] === 'step' && count($r) >= 5) $sum['step'][] = ['id' => $r[1], 'installed' => $r[2] === 'yes', 'changed' => $r[3] === 'yes', 'name' => $r[4]];
        elseif (count($r) >= 2) $sum[$r[0]] = $r[1];
    }
    $pending = isset($sum['version']);
    if ($applying) {
        $zipBox = '<section class="card" id="upload"><h2>Aggiornamento da file zip</h2>
<p><span class="badge run">Aggiornamento in corso</span> L\'avanzamento è in <a href="#job">Ultima operazione</a>. Per qualche secondo il pannello può non rispondere.</p></section>';
    } elseif ($pending) {
        $files = '';
        foreach ($sum['file'] as [$kind, $path]) $files .= '<li>' . ($kind === 'new' ? '<span class="badge run">nuovo</span> ' : '') . '<code>' . h($path) . '</code></li>';
        $steps = '';
        foreach ($sum['step'] as $st) {
            if (!$st['installed']) continue;
            $script = ['02' => '02-web-stack.sh', '03' => '03-mail-server.sh', '04' => '04-ftp-server.sh', '05' => '05-docker.sh', '06' => '06-dns-server.sh'][$st['id']];
            $steps .= '<label class="check"><input type="checkbox" name="steps[]" value="' . h($st['id']) . '"' . ($st['changed'] ? ' checked' : '') . '> '
                . '<code>' . h($script) . '</code> (' . h($st['name']) . ')' . ($st['changed'] ? ' <span class="badge run">cambiato</span>' : '') . '</label>';
        }
        $uprob = ($sum['problem'] ?? '-') !== '-' ? $sum['problem'] : '';
        [$new, $n, $rel] = [$sum['version'], count($sum['file']), $sum['relation'] ?? '-'];
        $nf = $n === 1 ? '1 file è diverso' : "$n file sono diversi";
        // [etichetta accanto alla versione, avviso, pulsante, classe del pulsante, richiesta di conferma]
        $copy = 'I file della cartella di origine vengono sostituiti (ne viene salvata una copia).';
        [$tag, $note, $apply, $class, $confirm] = match (true) {
            $rel === 'same' && $n === 0 => ['<span class="badge">già installata</span>', '<strong>Versione già installata, nessun file cambiato.</strong> Non c\'è nulla da aggiornare: puoi scartare lo zip.
Reinstallare serve solo a riparare il pannello o a rilanciare uno script.', 'Reinstalla comunque', '', "La versione $new è già installata. Reinstallarla comunque?"],
            $rel === 'same' => ['<span class="badge warn">stessa versione</span>', '<strong>Stesso numero di versione, ma ' . $nf . '</strong> dalla cartella di origine. Controlla l\'elenco qui sotto prima di applicare.',
                'Applica comunque', 'warn', "Lo zip ha la stessa versione installata ($new), ma $nf. Applicarlo comunque? $copy"],
            $rel === 'older' => ['<span class="badge warn">più vecchia</span>', '<strong>Stai tornando dalla ' . h($installed) . ' alla ' . h($new) . '.</strong> Le funzioni aggiunte dopo la ' . h($new)
                . ' non saranno più disponibili, e ciò che è stato configurato con quelle funzioni può non funzionare.', "Torna alla versione $new", 'warn', "Tornare dalla versione $installed alla $new? $copy"],
            default => [$rel === 'newer' ? '<span class="badge ok">più recente</span>' : '', '', 'Applica aggiornamento', 'primary', "Applicare l'aggiornamento? $copy"],
        };
        $discard = button_form('/system/upload-discard', [], 'Scarta lo zip', $apply === 'Reinstalla comunque' ? 'primary' : 'small', 'Scartare lo zip caricato?');
        $zipBox = '<section class="card" id="upload"><h2>Aggiornamento da file zip: in attesa di conferma</h2>
<dl><dt>Versione nello zip</dt><dd>' . h($new) . ' ' . $tag . '</dd>
<dt>Versione installata</dt><dd>' . h($installed) . '</dd>
<dt>Caricato il</dt><dd>' . h($sum['received'] ?? '') . '</dd>
<dt>Cartella di origine</dt><dd><code>' . h($sum['source'] ?? '-') . '</code></dd></dl>'
            . ($uprob !== '' ? '<div class="flash warn"><strong>Aggiornamento non possibile:</strong> ' . h($uprob) . '</div>' : '')
            . ($uprob === '' && $note !== '' ? '<div class="flash warn">' . $note . '</div>' : '')
            . '<details><summary>File nuovi o cambiati: ' . count($sum['file']) . '</summary><ul class="files">' . ($files ?: '<li class="muted">nessuno</li>') . '</ul></details>'
            . ($apply === 'Reinstalla comunque' ? $discard : '')
            . only('/system/upload-apply', '<form method="post" action="/system/upload-apply" data-busy data-confirm="' . h($confirm) . '">' . csrf_field() . '
<h3>Script da rilanciare</h3>' . ($steps !== '' ? '<div class="stack">' . $steps . '</div>' : '<p class="muted">Nessun componente installato oltre al pannello.</p>') . '
<p class="muted">Sono proposti gli script cambiati dei componenti installati: aggiornano configurazione e database del
componente. Lo script 01 (SSH e firewall) non viene mai rilanciato da qui. Alla fine viene sempre aggiornato il pannello.
Prima di copiare i file viene salvata una copia della cartella di origine in <code>/var/backups/server-setup</code>
(ultime 10); <code>config/server.conf</code> non viene mai toccato.</p>
<div class="buttons"><button class="btn ' . $class . '"' . ($running || $uprob !== '' ? ' disabled' : '') . '>' . h($apply) . '</button></div></form>')
            . ($apply === 'Reinstalla comunque' ? '' : $discard) . '</section>';
    } else {
        $zipBox = only('/system/upload', '<section class="card" id="upload"><h2>Aggiornamento da file zip</h2>
<form method="post" action="/system/upload" enctype="multipart/form-data" data-busy>' . csrf_field() . '
<label>File zip con i file di origine <input type="file" name="zip" accept=".zip,application/zip" required></label>
<p class="muted">Comprimi la cartella <code>source</code> (o il suo contenuto) e caricala qui, al massimo 64 MB. Lo zip viene
controllato e scompattato in un\'area di prova: prima di applicarlo vedi la versione, i file cambiati e gli script che
verranno rilanciati.</p>
<button class="btn primary"' . ($running ? ' disabled' : '') . '>Carica e controlla</button></form></section>');
    }

    $jobBox = '';
    if ($job) {
        // dettagli aperti mentre l'operazione è in corso o se è fallita, chiusi altrimenti
        $open = $running || $job['rc'] !== '0';
        $jobBox = '<section class="card" id="job" data-running="' . ($running ? '1' : '0') . '"><h2>Ultima operazione</h2>
<p><b>' . h(sys_job_label($job)) . '</b> · avviata alle ' . h(date('H:i:s', $job['start'])) . ' del ' . h(date('d/m/Y', $job['start']))
            . ' · <span id="job-state">' . sys_job_badge($job) . '</span></p>
<details class="job-details"' . ($open ? ' open' : '') . '><summary>Dettagli</summary>
<pre class="log" id="job-log">' . h($job['log'] ?: '(nessun messaggio)') . '</pre></details></section>
<script nonce="' . csp_nonce() . '">
(function () {
  var box = document.getElementById("job");
  if (!box || box.getAttribute("data-running") !== "1") return;
  var pre = document.getElementById("job-log");
  pre.scrollTop = pre.scrollHeight;
  var t = setInterval(function () {
    fetch("/system/job", {credentials: "same-origin"}).then(function (r) { return r.ok ? r.json() : null; }).then(function (j) {
      if (!j) return;
      pre.textContent = j.log || "(nessun messaggio)"; pre.scrollTop = pre.scrollHeight;
      if (j.state !== "running") { clearInterval(t); location.reload(); }
    }).catch(function () {});  // il pannello può non rispondere durante l\'aggiornamento
  }, 2000);
})();
</script>';
    }
    return '<section class="card" id="panel">' . $cmd . '</section>' . $zipBox . $jobBox;
}

/** Scheda Dashboard */
function sys_page_dashboard(): string {
    $job = sys_job();
    $running = $job && $job['state'] === 'running';
    // ---------------------------------------------- database di sistema
    $rows = '';
    foreach (helper_rows(['db', 'sysdb-list']) as $r) {
        if (count($r) < 4) continue;
        $rows .= '<tr><td><code>' . h($r[0]) . '</code></td><td>' . h($r[3] === '-' ? '' : $r[3]) . '</td>'
            . '<td class="num">' . h(sys_bytes((int)$r[1])) . '</td><td class="num">' . h($r[2]) . '</td></tr>';
    }
    $dbBox = '<section class="card"><h2>Database di sistema</h2>'
        . ($rows === '' ? '<p class="muted">MariaDB non installato o non raggiungibile.</p>'
            : '<table><tr><th>Database</th><th>Uso</th><th class="num">Dimensione</th><th class="num">Tabelle</th></tr>' . $rows . '</table>
<p class="muted">Database usati da MariaDB e dai servizi installati: sono protetti e non compaiono nella sezione Database.
La dimensione è quella stimata da MariaDB (dati e indici).</p>') . '</section>';

    // ---------------------------------------------- moduli mancanti dei siti
    $miss = helper_rows(['sys', 'modules-missing']);
    $mrows = ''; $pkgs = [];
    foreach ($miss as $r) {
        if (count($r) < 6) continue;
        [$type, $name, $state, $hint, $fix, $sites] = $r;
        $label = ['nophp' => 'il sito non usa PHP', 'disabled' => 'presente ma non attivo', 'missing' => 'mancante'][$state] ?? $state;
        $links = implode(' ', array_map(fn($f) => '<a href="/sites/view?fqdn=' . h(urlencode($f)) . '#modules">' . h($f) . '</a>', explode(' ', $sites)));
        $sel = ''; $act = '';
        if (str_starts_with($fix, 'pkg:')) {
            $p = substr($fix, 4);
            if (preg_match(SYS_RE_PKG, $p)) {
                $pkgs[] = $p;
                $sel = only('/system/pkg-install', '<input type="checkbox" name="pkg[]" value="' . h($p) . '" form="pkg-form" data-pkg="' . h($p) . '" aria-label="' . h($p) . '">');
                $act = '<code>' . h($p) . '</code>';
            }
        } elseif (str_starts_with($fix, 'phpenmod:')) {
            [, $v, $m] = explode(':', $fix) + [null, '', ''];
            $act = button_form('/system/mod-enable', ['type' => 'php', 'ver' => $v, 'mod' => $m], 'Attiva', 'small', "Attivare il modulo PHP $m per PHP $v?");
        } elseif (str_starts_with($fix, 'a2enmod:')) {
            $m = substr($fix, 8);
            $act = button_form('/system/mod-enable', ['type' => 'apache', 'mod' => $m], 'Attiva', 'small', "Attivare il modulo Apache $m?");
        }
        $mrows .= '<tr><td>' . $sel . '</td><td>' . h($type) . '</td><td><code>' . h($name) . '</code></td>'
            . '<td><span class="badge off">' . h($label) . '</span></td><td>' . $links . '</td>'
            . '<td>' . ($act !== '' ? $act : '<small>' . h($hint === '-' ? '' : $hint) . '</small>') . '</td></tr>';
    }
    $modBox = '<section class="card" id="modules"><h2>Siti web: moduli mancanti</h2>'
        . ($mrows === ''
            ? '<p class="muted">Nessun modulo mancante. I moduli che servono a un sito si vedono e si aggiungono nella scheda di ogni sito («Moduli necessari al sito»).</p>'
            : '<table><tr><th></th><th>Tipo</th><th>Modulo</th><th>Stato</th><th>Serve a</th><th>Pacchetto / azione</th></tr>' . $mrows . '</table>' . only('/system/pkg-install', '
<p class="muted">Seleziona i pacchetti da installare (finiscono nel campo qui sotto) oppure scrivili a mano, separati da spazio.
Sono ammessi solo pacchetti di moduli: <code>phpX.Y-nome</code> e <code>libapache2-mod-nome</code>. Dopo l\'installazione
PHP-FPM e Apache vengono ricaricati.</p>'))
        . only('/system/pkg-install', '<form method="post" action="/system/pkg-install" id="pkg-form" data-busy>' . csrf_field() . '
<div class="row"><label>Pacchetti da installare <input name="pkgs" id="pkgs" placeholder="es. php8.4-intl php8.4-redis" autocomplete="off"></label></div>
<button class="btn primary"' . ($running ? ' disabled' : '') . '>Installa</button></form>
<script nonce="' . csp_nonce() . '">
document.querySelectorAll("input[data-pkg]").forEach(function (c) {
  c.addEventListener("change", function () {
    var f = document.getElementById("pkgs"), l = f.value.split(/\s+/).filter(Boolean), p = c.getAttribute("data-pkg");
    l = l.filter(function (x) { return x !== p; });
    if (c.checked) l.push(p);
    f.value = l.join(" ");
  });
});
</script>') . '</section>';
    return $dbBox . $modBox;
}

/** Scheda Apache */
function sys_page_apache(): string {
    $rows = '';
    foreach (helper_rows(['sys', 'apache-modules']) as $r) {
        if (count($r) < 4) continue;
        [$m, $st, $lock, $sites] = $r;
        $on = $st === 'on';
        $note = match ($lock) {
            'required' => 'necessario al server',
            'incompatible' => 'non compatibile con PHP-FPM',
            'sites' => 'usato da ' . implode(', ', array_map(fn($f) => link_if('/sites/view?fqdn=' . urlencode($f) . '#modules', h($f)), explode(' ', $sites))),
            default => '',
        };
        $act = $lock !== '-' ? '' : button_form('/system/apache-mod', ['mod' => $m, 'on' => $on ? '0' : '1'], $on ? 'Disattiva' : 'Attiva', $on ? 'small warn' : 'small',
            $on ? "Disattivare il modulo Apache $m? Se un sito lo usa senza averlo indicato, può smettere di funzionare." : "Attivare il modulo Apache $m?");
        $rows .= '<tr' . filter_row(['modulo' => $m . ' ' . (SYS_APACHE_DESC[$m] ?? ''), 'stato' => $st]) . '><td><code>' . h($m) . '</code></td><td>' . h(SYS_APACHE_DESC[$m] ?? '') . '</td>'
            . '<td>' . ($on ? badge(true) : '<span class="badge">disattivato</span>') . '</td><td>' . ($note !== '' ? '<small class="muted">' . $note . '</small>' : $act) . '</td></tr>';
    }
    $html = '<section class="card" id="apache-modules"><h2>Moduli</h2>' . ($rows === '' ? '<p class="muted">Elenco dei moduli non disponibile.</p>'
        : '<p class="muted">Moduli installati sul server. Se con una modifica Apache non riparte, torna da solo ai moduli di prima.</p>'
        . filter_bar('apache-table', [
            ['key' => 'modulo', 'label' => 'Modulo', 'type' => 'text', 'placeholder' => 'es. rewrite, cache'],
            ['key' => 'stato', 'label' => 'Stato', 'type' => 'multi', 'options' => ['on' => 'attivo', 'off' => 'disattivato']],
        ]) . '<div class="scroll"><table id="apache-table"><tr><th>Modulo</th><th>A che cosa serve</th><th>Stato</th><th></th></tr>' . $rows . '</table></div>') . '</section>';

    // ---------------------------------------------- porte dei siti
    $edit = can_do('/system/port-add'); $rows = '';
    foreach (helper_rows(['sys', 'port-list']) as $r) {
        [$p, $proto, $open, $sites] = $r + ['', '', '', '-'];
        $l = $sites === '-' ? [] : explode(' ', $sites);
        $rows .= '<tr><td><b>' . h($p) . '</b></td><td>' . h(strtoupper($proto)) . '</td><td>' . ($open === 'yes' ? badge(true, 'aperta') : '<span class="badge">chiusa</span>') . '</td><td>'
            . ($l ? implode(', ', array_map(fn($f) => link_if('/sites/view?fqdn=' . urlencode($f), h($f)), $l)) : '<span class="muted">nessuno</span>') . '</td><td>'
            . ($l ? '' : button_form('/system/port-del', ['port' => $p], 'Togli', 'small warn', "Togliere la porta $p da quelle ammesse?")) . '</td></tr>';
    }
    $html .= '<section class="card" id="ports"><h2>Porte dei siti</h2>
<p class="muted">Oltre a 80 e 443, un sito può usare solo una porta di questo elenco: si sceglie nella scheda del sito. Una porta è aperta, anche nel firewall,
solo finché un sito attivo la usa. Ogni porta è HTTP oppure HTTPS per tutti i siti. Le app Docker non possono usare queste porte.</p>'
        . ($rows !== '' ? '<table><tr><th>Porta</th><th>Protocollo</th><th>Stato</th><th>Siti</th><th></th></tr>' . $rows . '</table>' : '<p>Nessuna porta ammessa oltre a 80 e 443.</p>')
        . ($edit ? '<form method="post" action="/system/port-add" data-busy>' . csrf_field() . '<div class="row"><label>Nuova porta <input name="port" inputmode="numeric" pattern="[0-9]{4,5}" required placeholder="8443" value="' . h($_SESSION['port_draft'][0] ?? '') . '"></label>
<label>Protocollo <select name="proto"><option value="https">HTTPS</option><option value="http"' . (($_SESSION['port_draft'][1] ?? '') === 'http' ? ' selected' : '') . '>HTTP</option></select></label></div>
<button class="btn primary">Aggiungi porta</button></form>' : '') . '</section>';
    unset($_SESSION['port_draft']);

    // ---------------------------------------------- parametri PHP
    $versions = array_values(array_filter(explode(' ', server_info()['php_versions'] ?? '')));
    $ver = in_array(get('php'), $versions, true) ? get('php') : (in_array(server_info()['php_default'] ?? '', $versions, true) ? server_info()['php_default'] : ($versions[0] ?? ''));
    $html .= '<section class="card" id="php"><h2>Parametri PHP</h2>';
    if ($ver === '') return $html . '<p class="muted">Nessuna versione di PHP installata.</p></section>';
    if (count($versions) > 1) {
        $html .= '<nav class="tabs">';
        foreach ($versions as $v) $html .= '<a href="' . h("/system?tab=apache&php=$v#php") . '"' . ($v === $ver ? ' class="active"' : '') . '>PHP ' . h($v) . '</a>';
        $html .= '</nav>';
    }
    $draft = $_SESSION['php_params_draft'][$ver] ?? [];
    unset($_SESSION['php_params_draft']);
    $fields = ''; $changed = 0; $edit = can_do('/system/php-params');
    foreach (helper_rows(['sys', 'php-params', $ver]) as $r) {
        [$k, $cur, $def] = $r + ['', '', ''];
        if (!isset(SYS_PHP_PARAMS[$k])) continue;
        [$label, $hint] = SYS_PHP_PARAMS[$k];
        if ($cur !== $def) $changed++;
        $val = $draft[$k] ?? $cur;
        $in = $k === 'display_errors'
            ? '<select name="p[' . h($k) . ']"' . ($edit ? '' : ' disabled') . '><option value="Off"' . ($val === 'Off' ? ' selected' : '') . '>No</option><option value="On"' . ($val === 'On' ? ' selected' : '') . '>Sì</option></select>'
            : '<input name="p[' . h($k) . ']" value="' . h($val) . '"' . ($edit ? ' required' : ' disabled') . '>';
        $shown = fn(string $v) => $k === 'display_errors' ? ($v === 'On' ? 'Sì' : 'No') : ($v === '' ? 'vuoto' : $v);
        $fields .= '<tr><td><b>' . h($label) . '</b><br><small class="muted"><code>' . h($k) . '</code></small></td><td>' . $in . '</td><td><small class="muted">' . h($hint)
            . '</small>' . ($cur !== $def ? '<br><small>modificato, predefinito: ' . h($shown($def)) . '</small>' : '') . '</td></tr>';
    }
    if ($fields === '') return $html . '<p class="muted">Parametri di PHP ' . h($ver) . ' non disponibili.</p></section>';
    $table = '<table class="params"><tr><th>Parametro</th><th>Valore</th><th></th></tr>' . $fields . '</table>';
    $html .= '<p class="muted">Valgono per tutti i siti con PHP ' . h($ver) . ', da subito e anche dopo gli aggiornamenti. Il pannello usa valori propri.</p>';
    return $html . ($edit ? '<form method="post" action="/system/php-params" data-busy>' . csrf_field() . '<input type="hidden" name="ver" value="' . h($ver) . '">' . $table
        . '<div class="buttons"><button class="btn primary">Salva parametri</button></div></form>' : $table)
        . ($changed ? button_form('/system/php-params-reset', ['ver' => $ver], 'Ripristina i valori predefiniti', 'small', "Riportare tutti i parametri di PHP $ver ai valori predefiniti?") : '') . '</section>';
}
/** Versione di PHP dal modulo, tra quelle installate */
function sys_php_version_post(): string {
    $v = post('ver');
    if (!in_array($v, explode(' ', server_info()['php_versions'] ?? ''), true)) { flash('error', 'Versione di PHP non valida.'); redirect(sys_tab_url('apache', 'php')); }
    return $v;
}

return [
    'id' => 'system', 'title' => 'Sistema', 'path' => '/system', 'order' => 85,
    'access' => [
        'GET /system' => 'system.view', 'GET /system/job' => 'system.view', 'POST /system/update' => 'system.manage',
        'POST /system/upload' => 'system.manage', 'POST /system/upload-apply' => 'system.manage', 'POST /system/upload-discard' => 'system.manage',
        'POST /system/pkg-install' => 'system.manage', 'POST /system/mod-enable' => 'system.manage',
        'POST /system/apache-mod' => 'system.manage', 'POST /system/port-add' => 'system.manage', 'POST /system/port-del' => 'system.manage', 'POST /system/php-params' => 'system.manage', 'POST /system/php-params-reset' => 'system.manage',
    ],
    'routes' => [
        'GET /system' => function () {
            if (get('tab') === 'users') redirect('/users');
            $tab = isset(SYS_TABS[get('tab')]) ? get('tab') : 'dashboard';
            page('Sistema', sys_tabs($tab) . match ($tab) { 'apache' => sys_page_apache(), 'updates' => sys_page_updates(), default => sys_page_dashboard() });
        },

        'GET /system/job' => function () {
            $j = sys_job();
            header('Content-Type: application/json');
            echo json_encode($j ? ['state' => $j['state'], 'rc' => $j['rc'], 'log' => $j['log']] : ['state' => 'none', 'log' => '']);
            exit;
        },

        'POST /system/update' => function () {
            sys_job_start('Aggiornamento del pannello', ['panel-update']);
        },

        'POST /system/upload' => function () {
            $f = $_FILES['zip'] ?? null;
            $err = match (true) {
                !$f || !is_array($f) => 'Nessun file ricevuto.',
                in_array($f['error'], [UPLOAD_ERR_INI_SIZE, UPLOAD_ERR_FORM_SIZE], true) => 'Il file supera i 64 MB.',
                $f['error'] === UPLOAD_ERR_NO_FILE => 'Scegli il file zip da caricare.',
                $f['error'] !== UPLOAD_ERR_OK => 'Caricamento non riuscito (codice ' . $f['error'] . ').',
                !is_uploaded_file($f['tmp_name']) => 'Caricamento non valido.',
                default => '',
            };
            if ($err === '' && file_get_contents($f['tmp_name'], false, null, 0, 4) !== "PK\x03\x04") $err = 'Il file non è uno zip.';
            if ($err !== '') { flash('error', $err); redirect(sys_tab_url('updates', 'upload')); }
            $r = helper(['sys', 'upload-receive'], (string)file_get_contents($f['tmp_name']));
            @unlink($f['tmp_name']);
            audit('Caricamento zip di aggiornamento', (string)$f['name'], $r['ok']);
            if ($r['ok']) flash('ok', 'Zip caricato e controllato: controlla il riepilogo qui sotto.');
            else flash('error', 'Zip non accettato.', trim($r['err'] ?: $r['out']));
            redirect(sys_tab_url('updates', 'upload'));
        },
        'POST /system/upload-apply' => function () {
            $steps = array_values(array_intersect(['02', '03', '04', '05', '06'], array_map('strval', (array)($_POST['steps'] ?? []))));
            sys_job_start('Aggiornamento da file zip', array_merge(['source-apply'], $steps));
        },
        'POST /system/upload-discard' => function () {
            run_action('Zip di aggiornamento scartato', ['sys', 'upload-discard']);
            redirect(sys_tab_url('updates', 'upload'));
        },

        'POST /system/pkg-install' => function () {
            $list = preg_split('/[\s,]+/', strtolower(post('pkgs')), -1, PREG_SPLIT_NO_EMPTY);
            foreach ((array)($_POST['pkg'] ?? []) as $p) $list[] = strtolower(trim((string)$p));
            $list = array_values(array_unique(array_filter($list)));
            if (!$list) { flash('error', 'Indica almeno un pacchetto da installare.'); redirect(sys_tab_url('dashboard', 'modules')); }
            if (count($list) > 30) { flash('error', 'Al massimo 30 pacchetti alla volta.'); redirect(sys_tab_url('dashboard', 'modules')); }
            $bad = array_filter($list, fn($p) => !preg_match(SYS_RE_PKG, $p));
            if ($bad) {
                flash('error', 'Pacchetti non ammessi: ' . implode(', ', $bad) . '. Sono ammessi solo phpX.Y-nome e libapache2-mod-nome.');
                redirect(sys_tab_url('dashboard', 'modules'));
            }
            sys_job_start('Installazione pacchetti', array_merge(['pkg-install'], $list));
        },

        'POST /system/mod-enable' => function () {
            $type = post('type'); $mod = post('mod'); $ver = post('ver');
            if ($type === 'php' && preg_match('/^[0-9]\.[0-9]+$/', $ver) && preg_match('/^[a-z0-9_]{1,40}$/', $mod)) {
                run_action("Attivazione del modulo PHP $mod (PHP $ver)", ['sys', 'mod-enable', 'php', $ver, $mod]);
            } elseif ($type === 'apache' && preg_match('/^[a-z0-9_]{1,40}$/', $mod)) {
                run_action("Attivazione del modulo Apache $mod", ['sys', 'mod-enable', 'apache', $mod]);
            } else {
                flash('error', 'Modulo non valido.');
            }
            redirect(sys_tab_url('dashboard', 'modules'));
        },

        'POST /system/apache-mod' => function () {
            $mod = post('mod'); $on = post('on') === '1';
            if (!preg_match('/^[a-z0-9_]{1,40}$/', $mod)) flash('error', 'Modulo non valido.');
            else run_action(($on ? 'Attivazione' : 'Disattivazione') . " del modulo Apache $mod", ['sys', $on ? 'mod-enable' : 'mod-disable', 'apache', $mod]);
            redirect(sys_tab_url('apache', 'apache-modules'));
        },
        'POST /system/port-add' => function () {
            $p = trim(post('port')); $proto = post('proto') === 'http' ? 'http' : 'https';
            if (!preg_match('/^[0-9]{1,5}$/', $p)) { flash('error', 'Porta non valida: un numero da 1024 a 65535.'); $ok = false; }
            else $ok = run_action("Porta $p", ['sys', 'port-add', $p, $proto]);
            if (!$ok) $_SESSION['port_draft'] = [substr($p, 0, 5), $proto];
            redirect(sys_tab_url('apache', 'ports'));
        },
        'POST /system/port-del' => function () {
            $p = post('port');
            if (!preg_match('/^[0-9]{1,5}$/', $p)) flash('error', 'Porta non valida.');
            else run_action("Eliminazione della porta $p", ['sys', 'port-del', $p]);
            redirect(sys_tab_url('apache', 'ports'));
        },
        'POST /system/php-params' => function () {
            $ver = sys_php_version_post(); $args = ['sys', 'php-params-set', $ver]; $err = []; $vals = [];
            foreach (SYS_PHP_PARAMS as $k => [$label]) {
                $v = trim((string)($_POST['p'][$k] ?? ''));
                $vals[$k] = substr($v, 0, 60);
                if (!preg_match('#^[A-Za-z0-9/_+-]{1,60}$#', $v)) $err[] = $label;
                else $args[] = "$k=$v";
            }
            $ok = false;
            if ($err) flash('error', 'Valori non validi: ' . implode(', ', $err) . '.');
            else {
                $r = helper($args);
                $ok = $r['ok'];
                audit('sys php-params-set', implode(' ', array_slice($args, 2)), $ok);
                // il motivo del rifiuto va letto subito, non nei dettagli
                if ($ok) flash('ok', "Parametri di PHP $ver salvati.");
                else flash('error', 'Parametri non salvati. ' . trim(preg_replace('/\s+/', ' ', $r['err'] ?: $r['out'])));
            }
            if (!$ok) $_SESSION['php_params_draft'] = [$ver => $vals];
            redirect("/system?tab=apache&php=$ver#php");
        },
        'POST /system/php-params-reset' => function () {
            $ver = sys_php_version_post();
            run_action("Ripristino dei parametri di PHP $ver", ['sys', 'php-params-reset', $ver]);
            redirect("/system?tab=apache&php=$ver#php");
        },
    ],
];
