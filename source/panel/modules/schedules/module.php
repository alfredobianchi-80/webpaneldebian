<?php
/** Modulo: esecuzione pianificata di script dei siti e generali (schedule-admin.sh) */
declare(strict_types=1);

const SC_STATUS = ['ok' => 'riuscita', 'fail' => 'non riuscita', 'timeout' => 'fuori tempo', 'aborted' => 'interrotta', 'running' => 'in corso'];
const SC_TRIGGER = ['auto' => 'automatica', 'manual' => 'manuale'];
const SC_TYPES = ['php' => 'file PHP', 'shell' => 'comandi', 'url' => 'indirizzo web'];
const SC_SCHED = ['minutes' => 'ogni X minuti', 'hours' => 'ogni X ore', 'daily' => 'ogni giorno', 'weekly' => 'ogni settimana', 'monthly' => 'ogni mese', 'manual' => 'manuale'];
const SC_MINUTES = [1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30];
const SC_DAYS = [1 => 'lunedì', 2 => 'martedì', 3 => 'mercoledì', 4 => 'giovedì', 5 => 'venerdì', 6 => 'sabato', 7 => 'domenica'];
const SC_USER = 'server-tasks';
const RE_SC_ID = '/^[1-9][0-9]{0,9}$/';

function sc_jobs(string $site = ''): array {
    $out = [];
    foreach (helper_rows($site !== '' ? ['schedule', 'job-list', $site] : ['schedule', 'job-list']) as $r) {
        $j = array_combine(['id', 'scope', 'site', 'title', 'type', 'target', 'args', 'runas', 'active', 'sched', 'every', 'at', 'days', 'max', 'by', 'next',
            'last', 'status', 'run'], array_slice(array_pad($r, 19, ''), 0, 19));
        $j['target'] = (string)@hex2bin($j['target']);
        $out[$j['id']] = $j;
    }
    return $out;
}
function sc_runs(int $limit): array {
    $out = [];
    foreach (helper_rows(['schedule', 'run-list', (string)$limit]) as $r) {
        $out[] = array_combine(['id', 'job', 'title', 'scope', 'site', 'trigger', 'started', 'secs', 'status', 'code', 'message'], array_slice(array_pad($r, 11, ''), 0, 11));
    }
    return $out;
}
/** running, failed */
function sc_status(): array {
    $s = ['running' => 0, 'failed' => 0];
    foreach (helper_rows(['schedule', 'status']) as $r) if (preg_match('/^(\w+)=(\d+)$/', $r[0], $m)) $s[$m[1]] = (int)$m[2];
    return $s;
}
/** Avviso per la pagina Stato: pianificazioni attive con l'ultima esecuzione non riuscita */
function sc_alert(): string {
    if (!can_route('GET /schedules') || sc_status()['failed'] === 0) return '';
    $items = ''; $n = 0;
    foreach (sc_jobs() as $j) {
        // Se è di nuovo in corso l'ultimo esito non è più nell'elenco: resta contata da sc_status()
        if ($j['active'] !== '1' || !in_array($j['status'], ['fail', 'timeout'], true) || ++$n > 5) continue;
        $items .= '<li>' . h($j['title']) . ' (' . h($j['scope'] === 'site' ? $j['site'] : 'generale') . '): ' . h(SC_STATUS[$j['status']])
            . ', ' . link_if('/schedules/run?id=' . $j['run'], h(bk_date($j['last']))) . '</li>';
    }
    return '<div class="flash error"><strong>Schedulazioni terminate in errore: ' . sc_status()['failed'] . '.</strong> <a href="/schedules?f_esito=fail,timeout">Vedi tutte</a>'
        . ($items !== '' ? '<ul>' . $items . '</ul>' : '') . '</div>';
}
function sc_badge(string $st): string {
    if ($st === '') return '<span class="muted">mai eseguita</span>';
    $cls = ['ok' => ' ok', 'fail' => ' err', 'timeout' => ' err', 'aborted' => ' off'][$st] ?? '';
    return '<span class="badge' . $cls . '">' . h(SC_STATUS[$st] ?? $st) . '</span>';
}
function sc_sched(array $j): string {
    $n = (int)$j['every'];
    return match ($j['sched']) {
        'minutes' => $n === 1 ? 'ogni minuto' : "ogni $n minuti",
        'hours' => ($n === 1 ? 'ogni ora' : "ogni $n ore") . ' dalle ' . $j['at'],
        'daily' => 'ogni giorno alle ' . $j['at'],
        'weekly' => $j['days'] === '1,2,3,4,5,6,7' ? 'ogni giorno alle ' . $j['at']
            : ($j['days'] === '1,2,3,4,5' ? 'dal lunedì al venerdì' : implode(', ', array_map(fn($d) => SC_DAYS[(int)$d] ?? '', explode(',', $j['days'])))) . ' alle ' . $j['at'],
        'monthly' => 'il giorno ' . $j['days'] . ' di ogni mese alle ' . $j['at'],
        default => 'manuale',
    };
}
function sc_suspended(array $j): bool {
    return $j['scope'] === 'site' && (sites_all()[$j['site']]['ENABLED'] ?? 'yes') === 'no';
}
/** Che cosa viene eseguito. Comandi, argomenti e indirizzi possono contenere password: li vede solo chi gestisce le pianificazioni */
function sc_what(array $j): string {
    if ($j['type'] === 'php') return '<code>' . h($j['target']) . '</code>' . (can('schedules.manage') && $j['args'] !== '' ? '<br><small>argomenti: ' . h($j['args']) . '</small>' : '');
    $h = h(ucfirst(SC_TYPES[$j['type']] ?? ''));
    if (can('schedules.manage')) {
        $first = strtok($j['target'], "\n");
        $h = '<code>' . h(mb_strimwidth((string)$first, 0, 70, '…')) . '</code>' . (strpos($j['target'], "\n") !== false ? '<br><small>su più righe</small>' : '');
    }
    return $h . ($j['runas'] === 'root' ? '<br><span class="badge err">come root</span>' : '');
}
function sc_when(array $j): string {
    return h(sc_sched($j)) . ($j['next'] !== '' && !sc_suspended($j) ? '<br><small>prossima: ' . h(bk_date($j['next'])) . '</small>' : '');
}
function sc_last(array $j): string {
    $b = sc_badge($j['status']);
    if ($j['run'] !== '' && $j['last'] !== '') $b .= '<br><small>' . link_if('/schedules/run?id=' . $j['run'], h(bk_date($j['last']))) . '</small>';
    return $b;
}
function sc_state(array $j): string {
    if ($j['active'] !== '1') return badge(false, '', 'disattivata');
    return sc_suspended($j) ? badge(false, '', 'sito sospeso') : badge(true, 'attiva');
}
function sc_buttons(array $j, string $back): string {
    $f = ['id' => $j['id'], 'back' => $back];
    return ($j['status'] === 'running' ? button_form('/schedules/job-do', $f + ['do' => 'stop'], 'Interrompi', 'small warn', 'Interrompere «' . $j['title'] . '»?')
            : (sc_suspended($j) ? '' : button_form('/schedules/job-do', $f + ['do' => 'run'], 'Esegui ora', 'small primary')))
        . only('/schedules/job', '<a class="btn small" href="/schedules/job?id=' . h($j['id']) . '">Modifica</a>')
        . ($j['active'] === '1' ? button_form('/schedules/job-do', $f + ['do' => 'disable'], 'Disattiva', 'small warn')
                                : button_form('/schedules/job-do', $f + ['do' => 'enable'], 'Attiva', 'small'));
}
function sc_site_url(string $fqdn): string { return '/sites/view?fqdn=' . urlencode($fqdn); }
function sc_site_link(array $x): string {
    return $x['scope'] === 'site' ? link_if(sc_site_url($x['site']), '<b>' . h($x['site']) . '</b>') : '<b>Generale</b>';
}
/** Siti di cui si possono eseguire script: solo quelli con PHP */
function sc_sites(): array {
    return array_keys(array_filter(sites_all(), fn($s) => preg_match('/^\d\.\d+$/', $s['PHP'] ?? '')));
}
function sc_tabs(string $cur): string {
    $h = '';
    foreach (['/schedules' => 'Pianificazioni', '/schedules/log' => 'Registro'] as $u => $l) {
        $h .= '<a href="' . $u . '"' . ($u === $cur ? ' class="active" aria-current="page"' : '') . '>' . $l . '</a>';
    }
    return '<nav class="tabs page-tabs">' . $h . '</nav>';
}
/** Ricarica la pagina finché c'è qualcosa in corso */
function sc_reload(): string {
    return '<script nonce="' . csp_nonce() . '">setTimeout(function () { location.reload(); }, 5000);</script>';
}
/** Dove tornare: la scheda del sito oppure l'elenco */
function sc_back(string $site): string {
    return $site !== '' && preg_match(RE_DOMAIN, $site) && isset(sites_all()[$site]) ? sc_site_url($site) . '#schedules' : '/schedules';
}
function sc_id(): string {
    $id = (string)($_POST['id'] ?? $_GET['id'] ?? '');
    if (!preg_match(RE_SC_ID, $id)) { flash('error', 'Elemento non valido.'); redirect('/schedules'); }
    return $id;
}

/** Riquadro «Script pianificati» nella scheda di un sito */
function sc_card(array $site): string {
    if (!can_route('GET /schedules')) return '';
    $fqdn = $site['FQDN'];
    $php = (bool)preg_match('/^\d\.\d+$/', $site['PHP'] ?? '');
    $jobs = sc_jobs($fqdn);
    if (!$jobs && !$php) return '';
    $rows = '';
    foreach ($jobs as $j) {
        $rows .= '<tr><td><b>' . h($j['title']) . '</b></td><td class="wrap">' . sc_what($j) . '</td><td>' . sc_when($j) . '</td><td>' . sc_last($j) . '</td><td>' . sc_state($j)
            . '</td><td class="actions">' . sc_buttons($j, $fqdn) . '</td></tr>';
    }
    return '
<section class="card" id="schedules"><h2>Script pianificati</h2>'
        . (!$php ? '<p class="flash warn">Il sito non usa PHP: gli script non vengono eseguiti.</p>' : '')
        . ($rows !== '' ? '<table><tr><th>Nome</th><th>File</th><th>Quando</th><th>Ultima</th><th>Stato</th><th></th></tr>' . $rows . '</table>' : '<p class="muted">Nessuno script pianificato.</p>') . '
<div class="buttons">' . ($php ? only('/schedules/job', '<a class="btn' . ($jobs ? '' : ' primary') . '" href="/schedules/job?site=' . h(urlencode($fqdn)) . '">+ Pianifica uno script</a>') : '')
        . ($jobs ? '<a class="btn" href="/schedules/log?' . h(http_build_query(['f_sito' => $fqdn])) . '">Registro</a>' : '') . '</div></section>';
}

/** Mostra i blocchi con data-when="campo=valore|valore" solo quando servono */
function sc_form_script(): string {
    return '<script nonce="' . csp_nonce() . '">
(function () {
  var f = document.getElementById("sc-form");
  function show() {
    f.querySelectorAll("[data-when]").forEach(function (b) {
      var ok = b.getAttribute("data-when").split(";").every(function (c) { c = c.split("="); return f.elements[c[0]] && c[1].split("|").indexOf(f.elements[c[0]].value) >= 0; });
      b.hidden = !ok;
      b.querySelectorAll("input,textarea,select").forEach(function (i) { i.disabled = !ok; });
    });
  }
  f.addEventListener("change", show); show();
})();
</script>';
}

return [
    'id' => 'schedules', 'title' => 'Schedulazione', 'path' => '/schedules', 'order' => 83,
    // 'schedules.manage' non va resa assegnabile: con gli script generali si eseguono comandi sul server, anche come root
    'access' => [
        'GET /schedules' => 'schedules.view', 'GET /schedules/log' => 'schedules.view', 'GET /schedules/run' => 'schedules.manage',
        'GET /schedules/job' => 'schedules.manage', 'POST /schedules/job' => 'schedules.manage', 'POST /schedules/job-do' => 'schedules.manage',
        'POST /schedules/job-del' => 'schedules.manage',
    ],
    'routes' => [
        // ------------------------------------------------- pianificazioni --
        'GET /schedules' => function () {
            $jobs = sc_jobs();
            $rows = ''; $failed = 0; $running = false;
            foreach ($jobs as $j) {
                if ($j['active'] === '1' && in_array($j['status'], ['fail', 'timeout'], true)) $failed++;
                if ($j['status'] === 'running') $running = true;
                $rows .= '<tr' . filter_row(['ambito' => $j['scope'], 'sito' => $j['site'], 'nome' => $j['title'], 'tipo' => $j['type'], 'sched' => $j['sched'], 'esito' => $j['status'] ?: 'none',
                        'stato' => $j['active'] !== '1' ? 'off' : (sc_suspended($j) ? 'susp' : 'on'), 'utente' => $j['by']]) . '>'
                    . '<td>' . sc_site_link($j) . '</td><td>' . h($j['title']) . ($j['by'] !== '' ? '<br><small>creata da ' . h($j['by']) . '</small>' : '') . '</td>'
                    . '<td class="wrap">' . sc_what($j) . '</td><td>' . sc_when($j) . '</td><td>' . sc_last($j) . '</td><td>' . sc_state($j) . '</td>'
                    . '<td class="actions">' . sc_buttons($j, '') . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="7" class="muted">Nessuno script pianificato.</td></tr>';
            $new = '';
            if (can_do('/schedules/job')) {      // sotto l'elenco
                $opts = '';
                foreach (sc_sites() as $s) $opts .= '<option>' . h($s) . '</option>';
                $new = '<section class="card"><h2>Nuova pianificazione</h2>' . ($opts !== '' ? '<form method="get" action="/schedules/job" class="bk-new"><label>Script PHP del sito <select name="site" required><option value="">scegli…</option>'
                    . $opts . '</select></label><button class="btn primary">Continua</button></form>' : '<p class="muted">Nessun sito con PHP attivo.</p>')
                    . '<div class="buttons"><a class="btn" href="/schedules/job?scope=general">+ Script generale</a></div></section>';
            }
            page('Schedulazione', sc_tabs('/schedules')
                . ($failed > 0 ? '<div class="flash error"><strong>Pianificazioni attive con l\'ultima esecuzione non riuscita: ' . $failed . '.</strong></div>' : '') . '
<section class="card">' . ($jobs ? filter_bar('sc-jobs', [
                ['key' => 'ambito', 'label' => 'Ambito', 'type' => 'multi', 'options' => ['site' => 'siti', 'general' => 'generali']],
                ['key' => 'sito', 'label' => 'Sito', 'type' => 'text'],
                ['key' => 'nome', 'label' => 'Nome', 'type' => 'text'],
                ['key' => 'tipo', 'label' => 'Tipo', 'type' => 'multi', 'options' => SC_TYPES],
                ['key' => 'sched', 'label' => 'Quando', 'type' => 'multi', 'options' => SC_SCHED],
                ['key' => 'esito', 'label' => 'Ultimo esito', 'type' => 'multi', 'options' => SC_STATUS + ['none' => 'mai eseguita']],
                ['key' => 'stato', 'label' => 'Stato', 'type' => 'multi', 'options' => ['on' => 'attiva', 'off' => 'disattivata', 'susp' => 'sito sospeso']],
                ['key' => 'utente', 'label' => 'Creata da', 'type' => 'multi', 'options' => filter_options(array_column($jobs, 'by'))],
            ]) : '') . '<table id="sc-jobs"><tr><th>Sito</th><th>Nome</th><th>Cosa</th><th>Quando</th><th>Ultima</th><th>Stato</th><th></th></tr>' . $rows . '</table>
<p class="muted">Gli orari sono quelli del server. Se il server era spento all\'orario previsto, lo script parte una volta sola alla riaccensione.</p></section>' . $new . ($running ? sc_reload() : ''));
        },

        'GET /schedules/job' => function () {
            $id = get('id');
            if ($id !== '') {
                $j = sc_jobs()[$id] ?? null;
                if (!$j) { flash('error', 'Pianificazione non trovata.'); redirect('/schedules'); }
                $scope = $j['scope']; $site = $j['site'];
            } else {
                $site = strtolower(get('site')); $scope = $site !== '' ? 'site' : 'general';
                if ($scope === 'site' && !in_array($site, sc_sites(), true)) { flash('error', 'Scegli un sito con PHP attivo.'); redirect('/schedules'); }
                $j = ['title' => '', 'type' => $scope === 'site' ? 'php' : 'shell', 'target' => '', 'args' => '', 'runas' => SC_USER, 'active' => '1', 'sched' => 'daily',
                      'every' => '0', 'at' => '03:00', 'days' => '', 'max' => '60'];
            }
            // Dopo un errore il modulo viene ripresentato con i valori inseriti
            $draft = $_SESSION['sc_draft'] ?? null; unset($_SESSION['sc_draft']);
            if ($draft && $draft['key'] === "$id|$scope|$site") $j = $draft['f'] + $j;
            $sel = fn(string $k, string $v) => (string)$j[$k] === $v ? ' selected' : '';
            $opts = '';
            foreach (SC_SCHED as $k => $l) $opts .= '<option value="' . $k . '"' . $sel('sched', $k) . '>' . h(ucfirst($l)) . '</option>';
            $mins = '';
            $em = $j['sched'] === 'minutes' ? (int)$j['every'] : 15;
            foreach (SC_MINUTES as $m) $mins .= '<option value="' . $m . '"' . ($m === $em ? ' selected' : '') . '>' . $m . '</option>';
            $week = $j['sched'] === 'weekly' ? explode(',', $j['days']) : [];
            $boxes = '';
            foreach (SC_DAYS as $n => $l) $boxes .= '<label class="check"><input type="checkbox" name="d' . $n . '" value="1"' . (in_array((string)$n, $week, true) ? ' checked' : '') . '> ' . h($l) . '</label>';
            if ($scope === 'site') {
                $s = sites_all()[$site] ?? [];
                $dir = ($s['SITE_DIR'] ?? '') . '/httpdocs/';
                $what = '<p>Lo script viene eseguito con l\'utente e la versione di PHP del sito (' . h($s['PHP'] ?? '?') . ') e con gli stessi limiti: può usare solo le cartelle del sito e non può lanciare altri programmi.</p>
<label>File PHP, a partire da <code>httpdocs</code> <input name="target" required maxlength="300" value="' . h($j['target']) . '" placeholder="es. cron/invio.php" autocomplete="off" spellcheck="false"></label>
<p class="muted">Cartella: <code>' . h($dir) . '</code>. Chi conosce l\'indirizzo del file può eseguirlo anche dal browser: se non deve succedere, all\'inizio dello script controlla che <code>PHP_SAPI</code> sia <code>cli</code>.</p>
<label>Argomenti (facoltativi) <input name="args" maxlength="500" value="' . h($j['args']) . '" pattern="[A-Za-z0-9._@+=:,\/ \-]*" data-hint="lettere, numeri, spazi e . _ @ + = : , / -" autocomplete="off" spellcheck="false"></label>';
            } else {
                $url = $j['type'] === 'url';
                $what = '<label>Tipo <select name="type"><option value="shell"' . $sel('type', 'shell') . '>Comandi o script</option><option value="url"' . $sel('type', 'url') . '>Indirizzo web da chiamare</option></select></label>
<div data-when="type=shell"><label>Comandi <textarea name="command" rows="6" required maxlength="20000" spellcheck="false" placeholder="es. /usr/local/bin/pulizia.sh --giorni 30">' . h($url ? '' : $j['target']) . '</textarea></label>
<p class="muted">Uno o più comandi bash. Per un file già sul server scrivi il percorso completo, per esempio <code>php /percorso/script.php</code> o <code>bash /percorso/script.sh</code>. Vale l\'esito dell\'ultimo comando;
con <code>set -e</code> sulla prima riga lo script si ferma al primo errore.</p>
<label>Esegui come <select name="runas"><option value="' . SC_USER . '"' . $sel('runas', SC_USER) . '>' . SC_USER . ' (senza privilegi, consigliato)</option><option value="root"' . $sel('runas', 'root') . '>root</option></select></label>
<p class="muted" data-when="runas=' . SC_USER . '">Può scrivere solo in <code>/var/lib/server-tasks</code>, <code>/tmp</code> e nelle cartelle in cui gli dai tu il permesso. Non legge i file dei siti.</p>
<p class="flash warn" data-when="runas=root">I comandi avranno il controllo completo del server. Se richiami un file, solo root deve poterlo modificare: chi può cambiarlo diventa di fatto root.</p></div>
<div data-when="type=url"><label>Indirizzo <input name="url" required maxlength="2000" value="' . h($url ? $j['target'] : '') . '" pattern="https?:\/\/.+" data-hint="deve iniziare con http:// o https://" placeholder="https://esempio.it/aggiorna" autocomplete="off" spellcheck="false"></label>
<p class="muted">L\'esecuzione è riuscita se l\'indirizzo risponde senza errori HTTP. La risposta finisce nel registro.</p></div>';
            }
            $back = sc_back($site);
            page($id !== '' ? 'Modifica pianificazione' : 'Nuova pianificazione', '
<form method="post" action="/schedules/job" class="card narrow" id="sc-form" data-busy data-validate novalidate>' . csrf_field() . '<input type="hidden" name="id" value="' . h($id) . '">
<input type="hidden" name="site" value="' . h($site) . '"><h2>' . ($scope === 'site' ? 'Sito ' . h($site) : 'Script generale') . '</h2>
<label>Nome <input name="title" maxlength="60" required value="' . h($j['title']) . '" placeholder="es. Invio newsletter"></label>' . $what . '
<label>Quando <select name="sched">' . $opts . '</select></label>
<div data-when="sched=minutes"><label>Ogni quanti minuti <select name="minutes">' . $mins . '</select></label></div>
<div data-when="sched=hours"><label>Ogni quante ore <input name="hours" type="number" min="1" max="168" required value="' . h($j['sched'] === 'hours' ? $j['every'] : '6') . '" data-hint="da 1 a 168"></label></div>
<div data-when="sched=weekly" class="perms"><p>Giorni della settimana</p>' . $boxes . '</div>
<div data-when="sched=monthly"><label>Giorno del mese <input name="mday" type="number" min="1" max="31" required value="' . h($j['sched'] === 'monthly' ? $j['days'] : '1') . '" data-hint="da 1 a 31"></label>
<p class="muted">Nei mesi più corti vale l\'ultimo giorno.</p></div>
<div data-when="sched=hours|daily|weekly|monthly"><label>All\'ora (per «Ogni X ore»: a partire da) <input name="at" type="time" required value="' . h($j['at'] ?: '03:00') . '"></label><p class="muted">Ora del server.</p></div>
<label>Durata massima in minuti <input name="max" type="number" min="1" max="1440" required value="' . h($j['max']) . '" data-hint="da 1 a 1440"></label>
<p class="muted">Se la supera, lo script viene fermato. Finché è in corso, gli orari successivi vengono saltati.</p>
<label class="check"><input type="checkbox" name="active" value="1"' . ($j['active'] === '1' ? ' checked' : '') . '> Attiva</label>
<div class="buttons"><button class="btn primary">Salva</button> <a class="btn" href="' . h($back) . '">Annulla</a></div></form>' . sc_form_script()
                . ($id !== '' ? '<section class="card narrow"><details class="danger-zone"><summary>Elimina pianificazione</summary><p class="muted">Viene eliminato anche il suo registro. Il file dello script resta.</p>'
                    . button_form('/schedules/job-del', ['id' => $id, 'back' => $site], 'Elimina', 'danger', 'Eliminare la pianificazione «' . $j['title'] . '» e il suo registro?') . '</details></section>' : ''),
                ['Schedulazione' => '/schedules'] + ($site !== '' ? [$site => sc_site_url($site)] : []) + [($id !== '' ? $j['title'] : 'Nuova') => '']);
        },

        'POST /schedules/job' => function () {
            $id = post('id'); $site = strtolower(post('site')); $scope = $site !== '' ? 'site' : 'general';
            if (($id !== '' && !preg_match(RE_SC_ID, $id)) || ($site !== '' && !preg_match(RE_DOMAIN, $site))) { flash('error', 'Dati non validi.'); redirect('/schedules'); }
            $sched = post('sched');
            $f = ['title' => post('title'), 'active' => post('active') === '1' ? '1' : '0', 'max' => post('max'), 'sched' => $sched, 'at' => post('at'),
                  'every' => $sched === 'minutes' ? post('minutes') : ($sched === 'hours' ? post('hours') : '0'),
                  'days' => $sched === 'monthly' ? post('mday') : implode(',', array_filter(array_keys(SC_DAYS), fn($d) => post("d$d") === '1'))];
            if ($scope === 'site') $f += ['target' => post('target'), 'args' => post('args')];
            else {
                $type = post('type') === 'url' ? 'url' : 'shell';
                $f += ['type' => $type, 'runas' => post('runas', SC_USER), 'target' => $type === 'url' ? post('url') : str_replace("\r", '', post('command'))];
            }
            $in = $id === '' ? "scope=$scope\n" . ($site !== '' ? "site=$site\n" : '') : '';
            foreach ($f as $k => $v) {
                // Il comando può avere più righe: passa in base64
                $in .= $scope === 'general' && $k === 'target' ? 'target64=' . base64_encode($v) . "\n" : $k . '=' . preg_replace('/[\x00-\x1f\x7f]/', '', $v) . "\n";
            }
            $args = ['schedule', 'job-save', (string)current_user()];
            if ($id !== '') $args[] = $id;
            if (!run_action('Pianificazione ' . $f['title'], $args, $in)) {
                $_SESSION['sc_draft'] = ['key' => "$id|$scope|$site", 'f' => $f];
                redirect('/schedules/job?' . http_build_query($id !== '' ? ['id' => $id] : ($site !== '' ? ['site' => $site] : ['scope' => 'general'])));
            }
            redirect(sc_back($site));
        },
        'POST /schedules/job-do' => function () {
            $id = sc_id(); $do = post('do');
            $labels = ['run' => 'Avvio dello script', 'stop' => 'Interruzione dello script', 'enable' => 'Attivazione della pianificazione', 'disable' => 'Disattivazione della pianificazione'];
            if (isset($labels[$do])) run_action($labels[$do], ['schedule', "job-$do", $id]);
            redirect(sc_back(post('back')));
        },
        'POST /schedules/job-del' => function () {
            $id = sc_id();
            redirect(run_action('Eliminazione della pianificazione', ['schedule', 'job-del', $id]) ? sc_back(post('back')) : '/schedules/job?id=' . $id);
        },

        // ------------------------------------------------------- registro --
        'GET /schedules/log' => function () {
            $limit = get('n') === 'all' ? 20000 : 500;
            $runs = sc_runs($limit);
            $rows = ''; $running = false;
            foreach ($runs as $r) {
                if ($r['status'] === 'running') $running = true;
                $rows .= '<tr' . filter_row(['ambito' => $r['scope'], 'sito' => $r['site'], 'nome' => $r['title'], 'data' => bk_date($r['started']), 'esito' => $r['status'], 'avvio' => $r['trigger']]) . '>'
                    . '<td>' . sc_site_link($r) . '</td><td>' . h($r['title']) . '<br><small>' . h(SC_TRIGGER[$r['trigger']] ?? '') . '</small></td>'
                    . '<td>' . h(bk_date($r['started'])) . '<br><small>durata ' . h(bk_secs($r['secs'])) . '</small></td>'
                    . '<td>' . sc_badge($r['status']) . ($r['message'] !== '' ? '<br><small>' . h($r['message']) . '</small>' : '') . '</td>'
                    . '<td class="actions">' . (can_route('GET /schedules/run') ? '<a class="btn small" href="/schedules/run?id=' . h($r['id']) . '">Dettagli</a>' : '') . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="5" class="muted">Nessuna esecuzione.</td></tr>';
            page('Schedulazione', sc_tabs('/schedules/log') . '
<section class="card">' . ($runs ? filter_bar('sc-runs', [
                ['key' => 'ambito', 'label' => 'Ambito', 'type' => 'multi', 'options' => ['site' => 'siti', 'general' => 'generali']],
                ['key' => 'sito', 'label' => 'Sito', 'type' => 'text'],
                ['key' => 'nome', 'label' => 'Nome', 'type' => 'text'],
                ['key' => 'data', 'label' => 'Data', 'type' => 'text', 'placeholder' => 'es. 31/12/2026'],
                ['key' => 'esito', 'label' => 'Esito', 'type' => 'multi', 'options' => SC_STATUS],
                ['key' => 'avvio', 'label' => 'Avvio', 'type' => 'multi', 'options' => SC_TRIGGER],
            ]) : '') . '<table id="sc-runs"><tr><th>Sito</th><th>Nome</th><th>Data e ora</th><th>Esito</th><th></th></tr>' . $rows . '</table>'
                . (count($runs) === $limit ? '<p class="muted">Sono mostrate le ultime ' . $limit . ' esecuzioni. ' . ($limit === 500 ? '<a href="/schedules/log?n=all">Mostra tutto il registro</a>' : '') . '</p>' : '') . '
<p class="muted">Per ogni pianificazione si conservano le ultime 200 esecuzioni, al massimo per 90 giorni.</p></section>' . ($running ? sc_reload() : ''));
        },

        'GET /schedules/run' => function () {
            $id = sc_id();
            $run = null;
            foreach (sc_runs(99999) as $r) if ($r['id'] === $id) { $run = $r; break; }
            if (!$run) { flash('error', 'Esecuzione non trovata.'); redirect('/schedules/log'); }
            $log = helper(['schedule', 'run-show', $id]);
            header('Cache-Control: no-store');
            $out = trim($log['ok'] ? $log['out'] : $log['err']);
            page($run['title'], '
<section class="card"><h2>Esecuzione del ' . h(bk_date($run['started'])) . '</h2>
<dl><dt>Sito</dt><dd>' . sc_site_link($run) . '</dd><dt>Avvio</dt><dd>' . h(SC_TRIGGER[$run['trigger']] ?? '') . '</dd>
<dt>Esito</dt><dd>' . sc_badge($run['status']) . ' ' . h($run['message']) . '</dd><dt>Durata</dt><dd>' . h(bk_secs($run['secs'])) . '</dd></dl>
<h2>Output</h2>' . ($run['status'] === 'running' ? '<p class="muted">Compare alla fine dell\'esecuzione.</p>' : '<pre class="log">' . h($out !== '' ? $out : '(nessun output)') . '</pre>') . '
<div class="buttons"><a class="btn" href="/schedules/job?id=' . h($run['job']) . '">Pianificazione</a></div></section>' . ($run['status'] === 'running' ? sc_reload() : ''),
                ['Schedulazione' => '/schedules/log', 'Esecuzione' => '']);
        },
    ],
];
