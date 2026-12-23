<?php
/** Modulo: Sistema (aggiornamento del pannello, database di sistema, moduli mancanti dei siti) */
declare(strict_types=1);

const SYS_RE_PKG = '/^(php[0-9]\.[0-9]+-[a-z0-9][a-z0-9.+-]{0,40}|libapache2-mod-[a-z0-9][a-z0-9.+-]{0,40})$/';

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
    redirect('/system#job');
}

return [
    'id' => 'system', 'title' => 'Sistema', 'path' => '/system', 'order' => 85,
    'access' => [
        'GET /system' => 'system.view', 'GET /system/job' => 'system.view', 'POST /system/update' => 'system.manage',
        'POST /system/upload' => 'system.manage', 'POST /system/upload-apply' => 'system.manage', 'POST /system/upload-discard' => 'system.manage',
        'POST /system/pkg-install' => 'system.manage', 'POST /system/mod-enable' => 'system.manage',
    ],
    'routes' => [
        'GET /system' => function () {
            // ---------------------------------------------- comandi di sistema
            $src = [];
            foreach (helper_rows(['sys', 'panel-source']) as $r) if (count($r) >= 2) $src[$r[0]] = $r[1];
            $installed = $src['installed_version'] ?? '-';
            $avail = $src['source_version'] ?? '-';
            $problem = ($src['problem'] ?? '-') !== '-' ? $src['problem'] : '';
            $newer = $avail !== '-' && $installed !== '-' && version_compare($avail, $installed, '>');
            $job = sys_job();
            $running = $job && $job['state'] === 'running';

            $cmd = '<h3>Aggiornamento del pannello</h3>
<dl><dt>Versione installata</dt><dd>' . h($installed) . '</dd>
<dt>Cartella di origine</dt><dd>' . (($src['source'] ?? '-') !== '-' ? '<code>' . h($src['source']) . '</code>' : '<span class="muted">non registrata</span>') . '</dd>
<dt>Versione nella cartella</dt><dd>' . h($avail) . ($newer ? ' <span class="badge ok">più recente</span>' : '') . '</dd></dl>' . only('/system/update', '
<p class="muted">Copia i nuovi file nella cartella di origine (la cartella <code>source</code>), poi premi il pulsante:
viene rilanciato <code>panel/install-panel.sh</code> da quella cartella. Durante l\'aggiornamento il pannello può non
rispondere per qualche secondo.</p>')
                . ($problem !== '' ? '<div class="flash warn"><strong>Aggiornamento non disponibile:</strong> ' . h($problem) . '</div>' : '')
                . ($problem === '' && !$running ? button_form('/system/update', [], $newer ? 'Aggiorna pannello alla ' . $avail : 'Reinstalla pannello', $newer ? 'primary' : '',
                    'Rilanciare install-panel.sh da ' . ($src['source'] ?? '') . '?') : '');

            // ---------------------------------------------- aggiornamento da file zip
            $sum = ['file' => [], 'step' => []];
            foreach (helper_rows(['sys', 'upload-summary']) as $r) {
                if ($r[0] === 'file' && count($r) >= 3) $sum['file'][] = [$r[1], $r[2]];
                elseif ($r[0] === 'step' && count($r) >= 5) $sum['step'][] = ['id' => $r[1], 'installed' => $r[2] === 'yes', 'changed' => $r[3] === 'yes', 'name' => $r[4]];
                elseif (count($r) >= 2) $sum[$r[0]] = $r[1];
            }
            $pending = isset($sum['version']);
            if ($pending) {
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
                $zipBox = '<div class="subsection" id="upload"><h3>Aggiornamento da file zip: in attesa di conferma</h3>
<dl><dt>Versione nello zip</dt><dd>' . h($sum['version']) . (version_compare($sum['version'], $installed, '>') ? ' <span class="badge ok">più recente</span>' : '') . '</dd>
<dt>Versione installata</dt><dd>' . h($installed) . '</dd>
<dt>Caricato il</dt><dd>' . h($sum['received'] ?? '') . '</dd>
<dt>Cartella di origine</dt><dd><code>' . h($sum['source'] ?? '-') . '</code></dd></dl>
<details><summary>File nuovi o cambiati: ' . count($sum['file']) . '</summary><ul class="files">' . ($files ?: '<li class="muted">nessuno</li>') . '</ul></details>'
                    . ($uprob !== '' ? '<div class="flash warn"><strong>Aggiornamento non possibile:</strong> ' . h($uprob) . '</div>' : '')
                    . only('/system/upload-apply', '<form method="post" action="/system/upload-apply" data-busy data-confirm="Applicare l\'aggiornamento? I file della cartella di origine vengono sostituiti (ne viene salvata una copia).">' . csrf_field() . '
<h4>Script da rilanciare</h4>' . ($steps !== '' ? '<div class="stack">' . $steps . '</div>' : '<p class="muted">Nessun componente installato oltre al pannello.</p>') . '
<p class="muted">Sono proposti gli script cambiati dei componenti installati: aggiornano configurazione e database del
componente. Lo script 01 (SSH e firewall) non viene mai rilanciato da qui. Alla fine viene sempre aggiornato il pannello.
Prima di copiare i file viene salvata una copia della cartella di origine in <code>/var/backups/server-setup</code>
(ultime 10); <code>config/server.conf</code> non viene mai toccato.</p>
<div class="buttons"><button class="btn primary"' . ($running || $uprob !== '' ? ' disabled' : '') . '>Applica aggiornamento</button></div></form>')
                    . button_form('/system/upload-discard', [], 'Scarta lo zip', 'small', 'Scartare lo zip caricato?') . '</div>';
            } else {
                $zipBox = only('/system/upload', '<div class="subsection" id="upload"><h3>Aggiornamento da file zip</h3>
<form method="post" action="/system/upload" enctype="multipart/form-data" data-busy>' . csrf_field() . '
<label>File zip con i file di origine <input type="file" name="zip" accept=".zip,application/zip" required></label>
<p class="muted">Comprimi la cartella <code>source</code> (o il suo contenuto) e caricala qui, al massimo 64 MB. Lo zip viene
controllato e scompattato in un\'area di prova: prima di applicarlo vedi la versione, i file cambiati e gli script che
verranno rilanciati.</p>
<button class="btn primary"' . ($running ? ' disabled' : '') . '>Carica e controlla</button></form></div>');
            }

            $jobBox = '';
            if ($job) {
                // dettagli aperti mentre l'operazione è in corso o se è fallita, chiusi altrimenti
                $open = $running || $job['rc'] !== '0';
                $jobBox = '<div class="subsection" id="job" data-running="' . ($running ? '1' : '0') . '"><h3>Ultima operazione</h3>
<p><b>' . h(sys_job_label($job)) . '</b> · avviata alle ' . h(date('H:i:s', $job['start'])) . ' del ' . h(date('d/m/Y', $job['start']))
                    . ' · <span id="job-state">' . sys_job_badge($job) . '</span></p>
<details class="job-details"' . ($open ? ' open' : '') . '><summary>Dettagli</summary>
<pre class="log" id="job-log">' . h($job['log'] ?: '(nessun messaggio)') . '</pre></details></div>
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
                    ? '<p class="muted">Nessun modulo mancante. I moduli richiesti si indicano nella scheda di ogni sito («Moduli richiesti dal sito»).</p>'
                    : '<table><tr><th></th><th>Tipo</th><th>Modulo</th><th>Stato</th><th>Richiesto da</th><th>Pacchetto / azione</th></tr>' . $mrows . '</table>' . only('/system/pkg-install', '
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

            page('Sistema', '<section class="card" id="commands"><h2>Comandi di sistema</h2>' . $cmd . $zipBox . $jobBox . '</section>' . $dbBox . $modBox . '<p class="muted">Altre sezioni verranno aggiunte qui.</p>');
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
            if ($err !== '') { flash('error', $err); redirect('/system#upload'); }
            $r = helper(['sys', 'upload-receive'], (string)file_get_contents($f['tmp_name']));
            @unlink($f['tmp_name']);
            audit('Caricamento zip di aggiornamento', (string)$f['name'], $r['ok']);
            if ($r['ok']) flash('ok', 'Zip caricato e controllato: verifica il riepilogo e applica l\'aggiornamento.');
            else flash('error', 'Zip non accettato.', trim($r['err'] ?: $r['out']));
            redirect('/system#upload');
        },
        'POST /system/upload-apply' => function () {
            $steps = array_values(array_intersect(['02', '03', '04', '05', '06'], array_map('strval', (array)($_POST['steps'] ?? []))));
            sys_job_start('Aggiornamento da file zip', array_merge(['source-apply'], $steps));
        },
        'POST /system/upload-discard' => function () {
            run_action('Zip di aggiornamento scartato', ['sys', 'upload-discard']);
            redirect('/system#upload');
        },

        'POST /system/pkg-install' => function () {
            $list = preg_split('/[\s,]+/', strtolower(post('pkgs')), -1, PREG_SPLIT_NO_EMPTY);
            foreach ((array)($_POST['pkg'] ?? []) as $p) $list[] = strtolower(trim((string)$p));
            $list = array_values(array_unique(array_filter($list)));
            if (!$list) { flash('error', 'Indica almeno un pacchetto da installare.'); redirect('/system#modules'); }
            if (count($list) > 30) { flash('error', 'Al massimo 30 pacchetti alla volta.'); redirect('/system#modules'); }
            $bad = array_filter($list, fn($p) => !preg_match(SYS_RE_PKG, $p));
            if ($bad) {
                flash('error', 'Pacchetti non ammessi: ' . implode(', ', $bad) . '. Sono ammessi solo phpX.Y-nome e libapache2-mod-nome.');
                redirect('/system#modules');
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
            redirect('/system#modules');
        },
    ],
];
