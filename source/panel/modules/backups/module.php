<?php
/** Modulo: backup di siti, database, app Docker e zone DNS (backup-admin.sh) */
declare(strict_types=1);

const BK_KINDS = ['site' => 'Sito', 'db' => 'Database', 'docker' => 'App Docker', 'dns' => 'Zona DNS'];
const BK_TYPES = ['local' => 'Cartella locale', 'ftps' => 'FTPS (TLS esplicito)', 'ftpsi' => 'FTPS (TLS implicito)', 'ftp' => 'FTP senza cifratura'];
const BK_STATUS = ['ok' => 'riuscito', 'warn' => 'riuscito con avvisi', 'fail' => 'fallito', 'aborted' => 'interrotto', 'running' => 'in corso'];
const BK_TRIGGER = ['auto' => 'automatico', 'manual' => 'manuale'];
const BK_FORMATS = ['archive' => 'archivio compresso', 'files' => 'file singoli'];
const RE_BK_ID = '/^[1-9][0-9]{0,9}$/';

function bk_dests(): array {
    static $out = null;
    if ($out !== null) return $out;
    $out = [];
    foreach (helper_rows(['backup', 'dest-list']) as $r) {
        if (count($r) < 10) continue;
        $out[$r[0]] = array_combine(['id', 'name', 'type', 'host', 'port', 'user', 'path', 'fp', 'jobs', 'haspw'], array_slice($r, 0, 10));
    }
    return $out;
}
function bk_jobs(string $kind = '', string $name = ''): array {
    $out = [];
    foreach (helper_rows($kind !== '' ? ['backup', 'job-list', $kind, $name] : ['backup', 'job-list']) as $r) {
        $r = array_pad($r, 25, '');
        $out[$r[0]] = array_combine(['id', 'kind', 'element', 'title', 'active', 'on', 'sched', 'every', 'at', 'dest', 'dest_name', 'dest_type', 'subdir',
            'format', 'keep', 'logs', 'volumes', 'stop', 'keys', 'by', 'next', 'queued', 'last', 'status', 'bytes'], array_slice($r, 0, 25));
    }
    return $out;
}
function bk_runs(int $limit): array {
    $out = [];
    foreach (helper_rows(['backup', 'run-list', (string)$limit]) as $r) {
        $out[] = array_combine(['id', 'job', 'title', 'kind', 'element', 'trigger', 'started', 'secs', 'bytes', 'status', 'message', 'dest', 'target', 'copy'],
            array_slice(array_pad($r, 14, ''), 0, 14));
    }
    return $out;
}
/** running, queued, failed */
function bk_status(): array {
    $s = ['running' => 0, 'queued' => 0, 'failed' => 0];
    foreach (helper_rows(['backup', 'status']) as $r) if (preg_match('/^(\w+)=(\d+)$/', $r[0], $m)) $s[$m[1]] = (int)$m[2];
    return $s;
}
function bk_bytes(string $b): string {
    if ($b === '') return '—';
    $n = (float)$b; $u = ['B', 'KB', 'MB', 'GB', 'TB']; $i = 0;
    while ($n >= 1024 && $i < 4) { $n /= 1024; $i++; }
    return number_format($n, $i === 0 || $n >= 100 ? 0 : 1, ',', '.') . ' ' . $u[$i];
}
function bk_date(string $d): string {
    return preg_match('/^(\d{4})-(\d\d)-(\d\d) (.+)$/', $d, $m) ? "$m[3]/$m[2]/$m[1] $m[4]" : $d;
}
function bk_secs(string $s): string {
    if ($s === '') return '—';
    $n = (int)$s;
    return $n < 60 ? "$n s" : ($n < 3600 ? intdiv($n, 60) . ' min ' . ($n % 60) . ' s' : intdiv($n, 3600) . ' h ' . intdiv($n % 3600, 60) . ' min');
}
function bk_badge(string $st): string {
    $cls = ['ok' => ' ok', 'warn' => ' ok', 'fail' => ' err', 'aborted' => ' err', 'running' => ''][$st] ?? '';
    return $st === '' ? '<span class="muted">mai eseguito</span>' : '<span class="badge' . $cls . '">' . h(BK_STATUS[$st] ?? $st) . '</span>';
}
function bk_sched(array $j): string {
    return match ($j['sched']) {
        'hours' => ($j['every'] === '1' ? 'ogni ora' : 'ogni ' . $j['every'] . ' ore') . ' dalle ' . $j['at'],
        'daily' => 'ogni giorno alle ' . $j['at'],
        default => 'manuale',
    };
}
/** Pagina dell'elemento */
function bk_element_url(string $kind, string $name): string {
    return ['site' => '/sites/view?fqdn=', 'db' => '/db/view?name=', 'docker' => '/docker/app?name=', 'dns' => '/dns/zone?z='][$kind] . urlencode($name);
}
function bk_element_link(string $kind, string $name): string { return link_if(bk_element_url($kind, $name), '<b>' . h($name) . '</b>'); }
/** Elementi di cui si può fare il backup: tipo => [nomi] */
function bk_elements(): array {
    $i = server_info();
    return array_filter([
        'site' => array_keys(sites_all()),
        'db' => array_keys(db_list()),
        'docker' => ($i['docker'] ?? 'no') === 'yes' ? array_keys(dk_apps()) : [],
        'dns' => ($i['dns'] ?? 'no') === 'yes' ? array_keys(dns_zones()) : [],
    ]);
}
function bk_valid_element(string $kind, string $name): bool {
    return match ($kind) {
        'site', 'dns' => (bool)preg_match(RE_DOMAIN, $name),
        'db' => (bool)preg_match('/^[a-z0-9_]{1,64}$/', $name),
        'docker' => (bool)preg_match('/^[a-z0-9][a-z0-9_-]{0,31}$/', $name),
        default => false,
    };
}
function bk_tabs(string $cur): string {
    $h = '';
    foreach (['/backups' => 'Registro', '/backups/jobs' => 'Backup impostati', '/backups/dests' => 'Destinazioni'] as $u => $l) {
        if (can_route('GET ' . $u)) $h .= '<a href="' . $u . '"' . ($u === $cur ? ' class="active" aria-current="page"' : '') . '>' . $l . '</a>';
    }
    return '<nav class="tabs page-tabs">' . $h . '</nav>';
}
function bk_id(string $back): string {
    $id = (string)($_POST['id'] ?? $_GET['id'] ?? '');
    if (!preg_match(RE_BK_ID, $id)) { flash('error', 'Elemento non valido.'); redirect($back); }
    return $id;
}
/** Dove tornare dopo un'azione su un backup: la scheda dell'elemento oppure l'elenco */
function bk_back(): never {
    $b = explode(':', post('back'), 2);
    redirect(count($b) === 2 && bk_valid_element($b[0], $b[1]) ? bk_element_url($b[0], $b[1]) . '#backup' : '/backups/jobs');
}
function bk_job_buttons(array $j, string $back): string {
    $f = ['id' => $j['id'], 'back' => $back];
    $busy = $j['queued'] !== '' || $j['status'] === 'running';
    return ($busy ? '<span class="badge">' . ($j['status'] === 'running' ? 'in corso' : 'in coda') . '</span>' : button_form('/backups/job-do', $f + ['do' => 'run'], 'Esegui ora', 'small primary'))
        . only('/backups/job', '<a class="btn small" href="/backups/job?id=' . h($j['id']) . '">Modifica</a>')
        . ($j['active'] === '1' ? button_form('/backups/job-do', $f + ['do' => 'disable'], 'Disattiva', 'small warn')
                                : button_form('/backups/job-do', $f + ['do' => 'enable'], 'Attiva', 'small'));
}
function bk_job_state(array $j): string {
    if ($j['active'] !== '1') return badge(false, '', 'disattivato');
    return $j['on'] === '1' ? badge(true) : badge(false, '', 'elemento sospeso');
}
/** Destinazione, formato e copie di un backup */
function bk_job_where(array $j): string {
    return h($j['dest_name']) . ($j['subdir'] !== '' ? '<br><small>' . h($j['subdir']) . '</small>' : '');
}
function bk_job_format(array $j): string {
    return h(BK_FORMATS[$j['format']] ?? '') . '<br><small>' . ($j['keep'] === '0' ? 'tutte le copie' : ($j['keep'] === '1' ? '1 copia' : h($j['keep']) . ' copie')) . '</small>';
}
function bk_job_last(array $j): string {
    return bk_badge($j['status']) . ($j['last'] !== '' ? '<br><small>' . h(bk_date($j['last'])) . ($j['bytes'] !== '' ? ', ' . h(bk_bytes($j['bytes'])) : '') . '</small>' : '');
}
function bk_job_when(array $j): string {
    return h(bk_sched($j)) . ($j['next'] !== '' ? '<br><small>prossimo: ' . h(bk_date($j['next'])) . '</small>' : '');
}

// Colonna «Backups» negli elenchi di siti, database, app e zone
const BK_SET = ['si' => 'sì', 'off' => 'solo disattivati', 'no' => 'no'];
/** Backup di un elemento: attivi, impostati, ultima esecuzione ('' = mai) e suo esito */
function bk_summary(string $kind, string $name): array {
    static $all = null;
    if ($all === null) {
        $all = [];
        foreach (can_route('GET /backups/jobs') ? bk_jobs() : [] as $j) {
            $s = &$all[$j['kind'] . ':' . $j['element']];
            $s ??= ['on' => 0, 'total' => 0, 'last' => '', 'status' => ''];
            $s['total']++;
            if ($j['active'] === '1' && $j['on'] === '1') $s['on']++;
            if ($j['last'] !== '' && $j['last'] >= $s['last']) { $s['last'] = $j['last']; $s['status'] = $j['status']; }
            unset($s);
        }
    }
    return $all["$kind:$name"] ?? ['on' => 0, 'total' => 0, 'last' => '', 'status' => ''];
}
function bk_col_head(): string { return can_route('GET /backups/jobs') ? '<th>Backups</th>' : ''; }
function bk_col(string $kind, string $name): string {
    if (!can_route('GET /backups/jobs')) return '';
    $s = bk_summary($kind, $name);
    if ($s['total'] === 0) return '<td class="muted">No</td>';
    return '<td><a href="' . h(bk_element_url($kind, $name)) . '#backup">' . ($s['on'] > 0 ? 'Sì (' . $s['on'] . ')' : 'Disattivati (' . $s['total'] . ')') . '</a><br>'
        . bk_badge($s['status']) . ($s['last'] !== '' ? '<br><small class="nowrap">' . h(bk_date($s['last'])) . '</small>' : '') . '</td>';
}
/** Valori della riga per i filtri di bk_col_filters() */
function bk_col_values(string $kind, string $name): array {
    if (!can_route('GET /backups/jobs')) return [];
    $s = bk_summary($kind, $name);
    return ['backup' => $s['on'] > 0 ? 'si' : ($s['total'] > 0 ? 'off' : 'no'), 'esito' => $s['total'] === 0 ? '' : ($s['status'] ?: 'none')];
}
function bk_col_filters(): array {
    return can_route('GET /backups/jobs') ? [
        ['key' => 'backup', 'label' => 'Backups', 'type' => 'multi', 'options' => BK_SET],
        ['key' => 'esito', 'label' => 'Ultimo backup', 'type' => 'multi', 'options' => BK_STATUS + ['none' => 'mai eseguito']],
    ] : [];
}

/** Riquadro «Backup» nella scheda di un sito, database, app o zona */
function bk_card(string $kind, string $name): string {
    if (!can_route('GET /backups/jobs')) return '';
    $jobs = bk_jobs($kind, $name);
    $on = trim(helper(['backup', 'element', $kind, $name])['out']) !== 'off';
    $rows = '';
    foreach ($jobs as $j) {
        $rows .= '<tr><td><b>' . h($j['title']) . '</b></td><td>' . bk_job_when($j) . '</td><td>' . bk_job_last($j) . '</td><td>' . bk_job_where($j)
            . '</td><td>' . bk_job_format($j) . '</td><td>' . bk_job_state($j) . '</td><td class="actions">' . bk_job_buttons($j, "$kind:$name") . '</td></tr>';
    }
    $e = ['kind' => $kind, 'element' => $name];
    return '
<section class="card" id="backup"><h2>Backup</h2>'
        . (!$on ? '<p class="flash warn">Tutti i backup di questo elemento sono sospesi: non partono in automatico.</p>' : '')
        . ($rows !== '' ? '<table><tr><th>Nome</th><th>Pianificazione</th><th>Ultimo</th><th>Destinazione</th><th>Formato</th><th>Stato</th><th></th></tr>' . $rows . '</table>'
                        : '<p class="muted">Nessun backup impostato.</p>') . '
<div class="buttons">' . only('/backups/job', '<a class="btn' . ($jobs ? '' : ' primary') . '" href="/backups/job?' . h(http_build_query($e)) . '">+ Nuovo backup</a>')
        . ($jobs || !$on ? ($on ? button_form('/backups/element', $e + ['on' => '0'], 'Sospendi tutti', 'warn', "Sospendere tutti i backup di $name?")
                                : button_form('/backups/element', $e + ['on' => '1'], 'Riattiva i backup', 'primary')) : '')
        . ($jobs ? '<a class="btn" href="/backups?' . h(http_build_query(['f_elemento' => $name])) . '">Registro</a>' : '') . '</div></section>';
}

/** Mostra i blocchi con data-when="campo=valore|valore[;campo=valore]" solo quando servono */
function bk_form_script(): string {
    return '<script nonce="' . csp_nonce() . '">
(function () {
  var f = document.getElementById("bk-form");
  function val(k) {
    if (k === "dtype") { var s = f.elements.dest, o = s && s.options[s.selectedIndex]; return o ? o.getAttribute("data-type") : ""; }
    var e = f.elements[k]; return e ? e.value : "";
  }
  function show() {
    f.querySelectorAll("[data-when]").forEach(function (b) {
      var ok = b.getAttribute("data-when").split(";").every(function (c) { c = c.split("="); return c[1].split("|").indexOf(val(c[0])) >= 0; });
      b.hidden = !ok;
      b.querySelectorAll("input").forEach(function (i) { i.disabled = !ok; });
    });
  }
  f.addEventListener("change", show); show();
  var t = f.elements.type, p = f.elements.port;
  if (t && p) t.addEventListener("change", function () { if (p.value === "21" || p.value === "990") p.value = ""; p.placeholder = t.value === "ftpsi" ? "990" : "21"; });
})();
</script>';
}

return [
    'id' => 'backups', 'title' => 'Backups', 'path' => '/backups', 'order' => 82,
    // 'backups.manage' non va resa assegnabile: decide che cosa copia root e dove, credenziali comprese
    'access' => [
        'GET /backups' => 'backups.view', 'GET /backups/jobs' => 'backups.view', 'GET /backups/dests' => 'backups.manage', 'GET /backups/run' => 'backups.manage',
        'GET /backups/job' => 'backups.manage', 'POST /backups/job' => 'backups.manage', 'POST /backups/job-do' => 'backups.manage',
        'POST /backups/job-del' => 'backups.manage', 'POST /backups/element' => 'backups.manage', 'GET /backups/dest' => 'backups.manage',
        'POST /backups/dest' => 'backups.manage', 'POST /backups/dest-do' => 'backups.manage',
    ],
    'routes' => [
        // ------------------------------------------------------- registro --
        'GET /backups' => function () {
            $limit = get('n') === 'all' ? 20000 : 500;
            $runs = bk_runs($limit);
            $st = bk_status();
            $rows = ''; $dests = [];
            foreach ($runs as $r) {
                $dests[] = $r['dest'];
                $rows .= '<tr' . filter_row(['tipo' => $r['kind'], 'elemento' => $r['element'], 'backup' => $r['title'], 'data' => bk_date($r['started']), 'dim' => $r['bytes'],
                        'esito' => $r['status'], 'dest' => $r['dest'], 'avvio' => $r['trigger']]) . '>'
                    . '<td>' . bk_element_link($r['kind'], $r['element']) . '<br><small>' . h(BK_KINDS[$r['kind']] ?? '') . '</small></td>'
                    . '<td>' . h($r['title']) . '<br><small>' . h(BK_TRIGGER[$r['trigger']] ?? '') . '</small></td>'
                    . '<td>' . h(bk_date($r['started'])) . '<br><small>durata ' . h(bk_secs($r['secs'])) . '</small></td>'
                    . '<td class="num">' . h(bk_bytes($r['bytes'])) . '</td>'
                    . '<td>' . bk_badge($r['status']) . ($r['message'] !== '' ? '<br><small>' . h($r['message']) . '</small>' : '') . '</td>'
                    . '<td class="wrap">' . h($r['dest']) . ($r['target'] !== '' && in_array($r['status'], ['ok', 'warn'], true)
                        ? '<br><small' . ($r['copy'] === '1' ? '>' : ' title="Copia eliminata o non più gestita dal pannello"><s>') . h(basename($r['target'])) . ($r['copy'] === '1' ? '' : '</s>') . '</small>' : '') . '</td>'
                    . '<td class="actions">' . only('/backups/job', '<a class="btn small" href="/backups/run?id=' . h($r['id']) . '">Dettagli</a>') . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="7" class="muted">Nessun backup eseguito.</td></tr>';
            $busy = $st['running'] + $st['queued'] > 0;
            page('Backups', bk_tabs('/backups')
                . ($st['failed'] > 0 ? '<div class="flash error"><strong>Backup attivi con l\'ultima esecuzione non riuscita: ' . $st['failed'] . '.</strong> '
                    . link_if('/backups/jobs?f_esito=fail,aborted', 'Vedi quali') . '</div>' : '')
                . ($busy ? '<div class="flash warn"><strong>In corso: ' . $st['running'] . ', in coda: ' . $st['queued'] . '.</strong> La pagina si aggiorna da sola.</div>
<script nonce="' . csp_nonce() . '">setTimeout(function () { location.reload(); }, 10000);</script>' : '') . '
<section class="card">' . ($runs ? filter_bar('bk-runs', [
                ['key' => 'tipo', 'label' => 'Tipo', 'type' => 'multi', 'options' => filter_options(array_column($runs, 'kind'), BK_KINDS)],
                ['key' => 'elemento', 'label' => 'Elemento', 'type' => 'text'],
                ['key' => 'backup', 'label' => 'Backup', 'type' => 'text'],
                ['key' => 'data', 'label' => 'Data', 'type' => 'text', 'placeholder' => 'es. 27/12/2026'],
                ['key' => 'dim', 'label' => 'Dimensione (MB)', 'type' => 'range', 'unit' => 1048576],
                ['key' => 'esito', 'label' => 'Esito', 'type' => 'multi', 'options' => BK_STATUS],
                ['key' => 'avvio', 'label' => 'Avvio', 'type' => 'multi', 'options' => BK_TRIGGER],
                ['key' => 'dest', 'label' => 'Destinazione', 'type' => 'multi', 'options' => filter_options($dests)],
            ]) : '') . '<table id="bk-runs"><tr><th>Elemento</th><th>Backup</th><th>Data e ora</th><th class="num">Dimensione</th><th>Esito</th><th>Destinazione</th><th></th></tr>' . $rows . '</table>'
                . (count($runs) === $limit ? '<p class="muted">Sono mostrate le ultime ' . $limit . ' esecuzioni. ' . ($limit === 500 ? '<a href="/backups?n=all">Mostra tutto il registro</a>' : '') . '</p>' : '') . '
<p class="muted">Il registro conserva un anno di esecuzioni, più quelle le cui copie esistono ancora. Un nome barrato indica una copia già eliminata o non più gestita dal pannello.</p></section>');
        },

        'GET /backups/run' => function () {
            $id = bk_id('/backups');
            $run = null;
            foreach (bk_runs(20000) as $r) if ($r['id'] === $id) { $run = $r; break; }
            if (!$run) { flash('error', 'Esecuzione non trovata.'); redirect('/backups'); }
            $log = helper(['backup', 'run-show', $id]);
            page('Backup di ' . $run['element'], '
<section class="card"><h2>Esecuzione del ' . h(bk_date($run['started'])) . '</h2>
<dl><dt>Elemento</dt><dd>' . h(BK_KINDS[$run['kind']] ?? '') . ' ' . bk_element_link($run['kind'], $run['element']) . '</dd>
<dt>Backup</dt><dd>' . h($run['title']) . ' <small class="muted">(' . h(BK_TRIGGER[$run['trigger']] ?? '') . ')</small></dd>
<dt>Esito</dt><dd>' . bk_badge($run['status']) . ' ' . h($run['message']) . '</dd>
<dt>Durata</dt><dd>' . h(bk_secs($run['secs'])) . '</dd><dt>Dimensione</dt><dd>' . h(bk_bytes($run['bytes'])) . '</dd>
<dt>Destinazione</dt><dd>' . h($run['dest']) . '</dd><dt>Copia</dt><dd class="wrap"><code>' . h($run['target'] ?: '—') . '</code>'
                . ($run['target'] !== '' && $run['copy'] !== '1' && in_array($run['status'], ['ok', 'warn'], true) ? ' <small class="muted">(eliminata o non più gestita dal pannello)</small>' : '') . '</dd></dl>
<h2>Messaggi</h2><pre class="log">' . h(trim($log['ok'] ? $log['out'] : $log['err'])) . '</pre></section>', ['Backups' => '/backups', 'Esecuzione' => '']);
        },

        // ----------------------------------------------- backup impostati --
        'GET /backups/jobs' => function () {
            $jobs = bk_jobs();
            $rows = '';
            foreach ($jobs as $j) {
                $state = $j['active'] !== '1' ? 'off' : ($j['on'] === '1' ? 'on' : 'susp');
                $rows .= '<tr' . filter_row(['tipo' => $j['kind'], 'elemento' => $j['element'], 'nome' => $j['title'], 'sched' => $j['sched'], 'esito' => $j['status'] ?: 'none',
                        'dest' => $j['dest_name'], 'formato' => $j['format'], 'stato' => $state, 'utente' => $j['by']]) . '>'
                    . '<td>' . bk_element_link($j['kind'], $j['element']) . '<br><small>' . h(BK_KINDS[$j['kind']] ?? '') . '</small></td>'
                    . '<td>' . h($j['title']) . ($j['by'] !== '' ? '<br><small>creato da ' . h($j['by']) . '</small>' : '') . '</td>'
                    . '<td>' . bk_job_when($j) . '</td><td>' . bk_job_last($j) . '</td><td>' . bk_job_where($j) . '</td><td>' . bk_job_format($j) . '</td>'
                    . '<td>' . bk_job_state($j) . '</td><td class="actions">' . bk_job_buttons($j, '') . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="8" class="muted">Nessun backup impostato.</td></tr>';
            $new = '';
            if (can_do('/backups/job')) {
                $opts = '';
                foreach (bk_elements() as $k => $names) {
                    $opts .= '<optgroup label="' . h(BK_KINDS[$k]) . '">';
                    foreach ($names as $n) $opts .= '<option value="' . h("$k:$n") . '">' . h((string)$n) . '</option>';
                    $opts .= '</optgroup>';
                }
                $new = $opts === '' ? '<p class="muted">Non c\'è ancora nessun sito, database, app o zona di cui fare il backup.</p>' : '
<form method="get" action="/backups/job" class="bk-new"><label>Nuovo backup di <select name="e" required><option value="">scegli…</option>' . $opts . '</select></label>
<button class="btn primary">Continua</button></form>';
            }
            page('Backups', bk_tabs('/backups/jobs') . ($new !== '' ? '<section class="card">' . $new . '</section>' : '') . '
<section class="card">' . ($jobs ? filter_bar('bk-jobs', [
                ['key' => 'tipo', 'label' => 'Tipo', 'type' => 'multi', 'options' => filter_options(array_column($jobs, 'kind'), BK_KINDS)],
                ['key' => 'elemento', 'label' => 'Elemento', 'type' => 'text'],
                ['key' => 'nome', 'label' => 'Nome', 'type' => 'text'],
                ['key' => 'sched', 'label' => 'Pianificazione', 'type' => 'multi', 'options' => ['manual' => 'manuale', 'hours' => 'ogni X ore', 'daily' => 'ogni giorno']],
                ['key' => 'esito', 'label' => 'Ultimo esito', 'type' => 'multi', 'options' => BK_STATUS + ['none' => 'mai eseguito']],
                ['key' => 'dest', 'label' => 'Destinazione', 'type' => 'multi', 'options' => filter_options(array_column($jobs, 'dest_name'))],
                ['key' => 'formato', 'label' => 'Formato', 'type' => 'multi', 'options' => BK_FORMATS],
                ['key' => 'stato', 'label' => 'Stato', 'type' => 'multi', 'options' => ['on' => 'attivo', 'off' => 'disattivato', 'susp' => 'elemento sospeso']],
                ['key' => 'utente', 'label' => 'Creato da', 'type' => 'multi', 'options' => filter_options(array_column($jobs, 'by'))],
            ]) : '') . '<table id="bk-jobs"><tr><th>Elemento</th><th>Backup</th><th>Pianificazione</th><th>Ultimo</th><th>Destinazione</th><th>Formato</th><th>Stato</th><th></th></tr>'
                . $rows . '</table></section>');
        },

        'GET /backups/job' => function () {
            $id = get('id');
            if ($id !== '') {
                $j = bk_jobs()[$id] ?? null;
                if (!$j) { flash('error', 'Backup non trovato.'); redirect('/backups/jobs'); }
                $kind = $j['kind']; $name = $j['element'];
            } else {
                [$kind, $name] = get('e') !== '' ? explode(':', get('e'), 2) + [1 => ''] : [get('kind'), get('element')];
                if (!bk_valid_element($kind, $name)) { flash('error', 'Scegli di cosa fare il backup.'); redirect('/backups/jobs'); }
                $j = ['id' => '', 'title' => 'Giornaliero', 'active' => '1', 'sched' => 'daily', 'every' => '6', 'at' => '02:00', 'dest' => '', 'subdir' => '', 'format' => 'archive',
                      'keep' => '7', 'logs' => '0', 'volumes' => '1', 'stop' => '1', 'keys' => '0'];
            }
            if (!bk_dests()) {
                $_SESSION['bk_return'] = '/backups/job?' . http_build_query($id !== '' ? ['id' => $id] : ['kind' => $kind, 'element' => $name]);
                flash('warn', 'Prima di impostare un backup serve una destinazione: creala qui, poi tornerai al backup.');
                redirect('/backups/dest');
            }
            // Dopo un errore il modulo viene ripresentato con i valori inseriti
            $draft = $_SESSION['bk_draft'] ?? null; unset($_SESSION['bk_draft']);
            if ($draft && $draft['key'] === "$id|$kind|$name") $j = $draft['f'] + $j;
            $every = $j['every'] === '0' || $j['every'] === '' ? '6' : $j['every'];
            $at = $j['at'] ?: '02:00';
            $dopts = '';
            foreach (bk_dests() as $d) {
                $dopts .= '<option value="' . h($d['id']) . '" data-type="' . ($d['type'] === 'local' ? 'local' : ($d['type'] === 'ftp' ? 'ftp' : 'ftps')) . '"' . ($d['id'] === (string)$j['dest'] ? ' selected' : '') . '>'
                    . h($d['name']) . ' (' . h($d['type'] === 'local' ? $d['path'] : BK_TYPES[$d['type']] . ', ' . $d['host']) . ')</option>';
            }
            $sel = fn(string $k, string $v) => $j[$k] === $v ? ' selected' : '';
            $box = fn(string $k, string $label) => '<label class="check"><input type="checkbox" name="' . $k . '" value="1"' . ($j[$k] === '1' ? ' checked' : '') . '> ' . $label . '</label>';
            $what = match ($kind) {
                'site' => '<p>Viene copiata la cartella <code>httpdocs</code>. Il database del sito ha un backup a parte, dalla sua scheda.</p>' . $box('logs', 'Copia anche i log'),
                'db' => '<p>Vengono esportati tabelle, viste, procedure, trigger ed eventi, senza fermare nulla. Utenti e password del database non sono compresi.</p>',
                'docker' => '<p>Viene copiata la cartella dell\'app, compreso il file compose.</p>' . $box('volumes', 'Copia anche i volumi Docker con nome')
                    . '<p class="muted">Molte app tengono lì i dati: senza volumi la copia potrebbe non bastare al ripristino.</p>'
                    . $box('stop', 'Ferma l\'app durante la copia') . '<p class="muted">Necessario se l\'app contiene un database: copiato mentre lavora può risultare inutilizzabile. '
                    . 'L\'app riparte appena la copia è pronta, prima dell\'invio.</p>',
                default => '<p>Viene copiato il file della zona in formato BIND.</p>' . $box('keys', 'Copia anche le chiavi DNSSEC')
                    . '<p class="muted">Servono per ricaricare una zona firmata su un altro server senza cambiare il record DS. Chi le ottiene può falsificare le risposte della zona.</p>',
            };
            page(($id !== '' ? 'Modifica backup' : 'Nuovo backup'), '
<form method="post" action="/backups/job" class="card narrow" id="bk-form" data-busy data-validate novalidate>' . csrf_field() . '<input type="hidden" name="id" value="' . h($id) . '">
<input type="hidden" name="kind" value="' . h($kind) . '"><input type="hidden" name="element" value="' . h($name) . '">
<h2>' . h(BK_KINDS[$kind]) . ' ' . h($name) . '</h2>' . $what . '
<label>Nome del backup <input name="title" maxlength="60" required value="' . h($j['title']) . '"></label>
<label>Periodicità <select name="sched"><option value="daily"' . $sel('sched', 'daily') . '>Ogni giorno</option><option value="hours"' . $sel('sched', 'hours') . '>Ogni X ore</option>
<option value="manual"' . $sel('sched', 'manual') . '>Manuale</option></select></label>
<div data-when="sched=hours"><label>Ogni quante ore <input name="every" type="number" min="1" max="168" required value="' . h($every) . '" data-hint="da 1 a 168"></label></div>
<div data-when="sched=daily|hours"><label>All\'ora (per «Ogni X ore»: a partire da) <input name="at" type="time" required value="' . h($at) . '"></label>
<p class="muted">Ora del server. Più backup alla stessa ora vengono eseguiti uno dopo l\'altro.</p></div>
<label>Destinazione <select name="dest" required>' . $dopts . '</select></label>
<p><a href="/backups/dest">Nuova destinazione</a></p>
<p class="flash warn" data-when="dtype=ftp">Con questa destinazione la password e il contenuto del backup viaggiano senza cifratura.</p>
<label>Sottocartella (facoltativa) <input name="subdir" value="' . h($j['subdir']) . '" placeholder="es. ' . h($kind === 'site' ? 'siti/' . $name : ($kind === 'db' ? 'database' : $kind)) . '"
 pattern="[A-Za-z0-9._@+=\\/ \-]*" data-hint="lettere, numeri, spazi e . _ @ + = - /"></label>
<label>Formato <select name="format"><option value="archive"' . $sel('format', 'archive') . '>Archivio compresso, con data e ora nel nome</option>
<option value="files"' . $sel('format', 'files') . '>File singoli, in una sottocartella con data e ora</option></select></label>'
                . (in_array($kind, ['site', 'docker'], true) ? '<p class="flash warn" data-when="format=files;dtype=ftp|ftps">Via FTP i file singoli perdono proprietario e permessi, i collegamenti simbolici non si copiano
e con molti file l\'invio è lento. L\'archivio conserva tutto.</p>' : '') . '
<label>Copie da conservare (0 = tutte) <input name="keep" type="number" min="0" max="9999" required value="' . h($j['keep']) . '"></label>
<p class="muted">Le più vecchie si eliminano solo dopo un backup riuscito. Con 0 lo spazio occupato cresce senza limite.</p>
<label class="check"><input type="checkbox" name="active" value="1"' . ($j['active'] === '1' ? ' checked' : '') . '> Attivo</label>
<div class="buttons"><button class="btn primary">Salva</button> <a class="btn" href="' . h(bk_element_url($kind, $name)) . '#backup">Annulla</a></div></form>' . bk_form_script()
                . ($id !== '' ? '<section class="card narrow"><details class="danger-zone"><summary>Elimina backup</summary>
<form method="post" action="/backups/job-del" data-confirm="Eliminare il backup ' . h($j['title']) . '?" data-busy>' . csrf_field() . '<input type="hidden" name="id" value="' . h($id) . '">
<label class="check"><input type="checkbox" name="copies" value="1"> Elimina anche tutte le copie già fatte</label>
<p class="muted">Senza questa scelta le copie restano nella destinazione, ma il pannello non le elimina più.</p><button class="btn danger">Elimina</button></form></details></section>' : ''),
                ['Backups' => '/backups/jobs', $name => bk_element_url($kind, $name), $id !== '' ? $j['title'] : 'Nuovo' => '']);
        },

        'POST /backups/job' => function () {
            $id = post('id'); $kind = post('kind'); $name = post('element');
            if (($id !== '' && !preg_match(RE_BK_ID, $id)) || !bk_valid_element($kind, $name)) { flash('error', 'Dati non validi.'); redirect('/backups/jobs'); }
            $f = ['title' => post('title'), 'sched' => post('sched'), 'every' => post('every', '0'), 'at' => post('at'), 'dest' => post('dest'), 'subdir' => post('subdir'),
                  'format' => post('format'), 'keep' => post('keep')];
            foreach (['active', 'logs', 'volumes', 'stop', 'keys'] as $k) $f[$k] = post($k) === '1' ? '1' : '0';
            $in = $id === '' ? "kind=$kind\nelement=$name\n" : '';
            foreach ($f as $k => $v) $in .= $k . '=' . preg_replace('/[\x00-\x1f\x7f]/', '', $v) . "\n";
            $args = ['backup', 'job-save', (string)current_user()];
            if ($id !== '') $args[] = $id;
            if (!run_action('Backup ' . $f['title'], $args, $in)) {
                $_SESSION['bk_draft'] = ['key' => "$id|$kind|$name", 'f' => $f];
                redirect('/backups/job?' . http_build_query($id !== '' ? ['id' => $id] : ['kind' => $kind, 'element' => $name]));
            }
            redirect(bk_element_url($kind, $name) . '#backup');
        },
        'POST /backups/job-do' => function () {
            $id = bk_id('/backups/jobs'); $do = post('do');
            $labels = ['run' => 'Avvio del backup', 'enable' => 'Attivazione del backup', 'disable' => 'Disattivazione del backup'];
            if (isset($labels[$do])) run_action($labels[$do], ['backup', "job-$do", $id]);
            bk_back();
        },
        'POST /backups/job-del' => function () {
            $id = bk_id('/backups/jobs');
            $args = ['backup', 'job-del', $id];
            if (post('copies') === '1') $args[] = '--copies';
            redirect(run_action('Eliminazione del backup', $args) ? '/backups/jobs' : '/backups/job?id=' . $id);
        },
        'POST /backups/element' => function () {
            $kind = post('kind'); $name = post('element');
            if (!bk_valid_element($kind, $name)) { flash('error', 'Elemento non valido.'); redirect('/backups/jobs'); }
            run_action("Backup di $name", ['backup', 'element', $kind, $name, post('on') === '1' ? 'on' : 'off']);
            redirect(bk_element_url($kind, $name) . '#backup');
        },

        // --------------------------------------------------- destinazioni --
        'GET /backups/dests' => function () {
            $rows = '';
            foreach (bk_dests() as $d) {
                $rows .= '<tr><td><b>' . h($d['name']) . '</b></td><td>' . h(BK_TYPES[$d['type']] ?? $d['type']) . '</td><td class="wrap">'
                    . ($d['type'] === 'local' ? '<code>' . h($d['path']) . '</code>' : h($d['host'] . ':' . $d['port']) . '<br><small>utente ' . h($d['user']) . ', cartella ' . h($d['path'] ?: '(quella iniziale)') . '</small>')
                    . '</td><td>' . h($d['jobs']) . '</td><td class="actions">' . button_form('/backups/dest-do', ['id' => $d['id'], 'do' => 'test'], 'Prova', 'small')
                    . '<a class="btn small" href="/backups/dest?id=' . h($d['id']) . '">Modifica</a>'
                    . ($d['jobs'] === '0' ? button_form('/backups/dest-do', ['id' => $d['id'], 'do' => 'del'], 'Elimina', 'small danger', 'Eliminare la destinazione ' . $d['name'] . '? Le copie già fatte restano.') : '') . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="5" class="muted">Nessuna destinazione.</td></tr>';
            // Certificato non riconosciuto dall'ultima prova: si accetta solo quello
            $cert = $_SESSION['bk_cert'] ?? null; unset($_SESSION['bk_cert']);
            $ask = '';
            if ($cert && isset(bk_dests()[$cert['id']])) {
                $d = bk_dests()[$cert['id']];
                $ask = '<div class="flash warn"><strong>' . ($d['fp'] !== '' ? 'Il certificato di ' . h($d['host']) . ' è cambiato' : 'Il certificato di ' . h($d['host']) . ' non è riconosciuto') . '</strong>
<p>È normale con un certificato autofirmato' . ($d['fp'] !== '' ? ' appena rinnovato' : '') . '. Confronta l\'impronta SHA-1 con quella del server, poi accettala: se in futuro cambia, i backup si fermano e viene chiesto di nuovo.</p>
<p class="wrap"><code>' . h($cert['fp']) . '</code></p>' . button_form('/backups/dest-do', ['id' => $d['id'], 'do' => 'trust', 'fp' => $cert['fp']], 'Accetta questo certificato', 'primary') . '</div>';
            }
            page('Backups', bk_tabs('/backups/dests') . $ask . '
<section class="card"><table><tr><th>Nome</th><th>Tipo</th><th>Dove</th><th>Backup</th><th></th></tr>' . $rows . '</table>
<div class="buttons"><a class="btn primary" href="/backups/dest">+ Nuova destinazione</a></div>
<p class="muted">Una copia sullo stesso disco del server protegge dagli errori, non dal guasto del disco né da chi prendesse il controllo del server: per i dati importanti usa anche una destinazione esterna.
I backup contengono password e dati personali, quindi chi accede alla destinazione può leggerli.</p></section>');
        },

        'GET /backups/dest' => function () {
            $id = get('id');
            $d = $id !== '' ? (bk_dests()[$id] ?? null) : ['name' => '', 'type' => 'ftps', 'host' => '', 'port' => '', 'user' => '', 'path' => '', 'fp' => '', 'jobs' => '0'];
            if (!$d) { flash('error', 'Destinazione non trovata.'); redirect('/backups/dests'); }
            $draft = $_SESSION['bk_ddraft'] ?? null; unset($_SESSION['bk_ddraft']);
            if ($draft && $draft['id'] === $id) $d = $draft['f'] + $d;
            $roots = array_filter(explode(' ', server_info()['backup_roots'] ?? ''));
            $local = $d['type'] === 'local';
            $opts = '';
            foreach (BK_TYPES as $k => $l) $opts .= '<option value="' . $k . '"' . ($d['type'] === $k ? ' selected' : '') . '>' . h($l) . '</option>';
            page($id !== '' ? 'Modifica destinazione' : 'Nuova destinazione', '
<form method="post" action="/backups/dest" class="card narrow" id="bk-form" data-busy data-validate novalidate>' . csrf_field() . '<input type="hidden" name="id" value="' . h($id) . '">
<label>Nome <input name="name" maxlength="60" required value="' . h($d['name']) . '" placeholder="es. NAS ufficio"></label>
<label>Tipo <select name="type">' . $opts . '</select></label>
<div data-when="type=local"><label>Cartella <input name="lpath" required value="' . h($local && $d['path'] !== '' ? $d['path'] : ($roots[0] ?? '')) . '"></label>
<p class="muted">Dentro una di queste: ' . implode(', ', array_map(fn($r) => '<code>' . h($r) . '</code>', $roots)) . '. Per aggiungerne altre, per esempio un secondo disco, imposta <code>BACKUP_LOCAL_ROOTS</code>
in <code>/opt/server-setup/config/server.conf</code> e nella cartella di origine degli script.</p></div>
<p class="flash warn" data-when="type=ftp">Password e contenuto dei backup viaggiano leggibili da chi si trova sul percorso. Se il server lo permette usa FTPS.</p>
<div data-when="type=ftp|ftps|ftpsi">
<div class="row"><label>Server <input name="host" required value="' . h($d['host']) . '" placeholder="ftp.esempio.it" autocomplete="off"></label>
<label>Porta <input name="port" inputmode="numeric" pattern="[0-9]{1,5}" value="' . h($d['port'] === '0' ? '' : $d['port']) . '" placeholder="' . ($d['type'] === 'ftpsi' ? '990' : '21') . '"></label></div>
<div class="row"><label>Utente <input name="user" required value="' . h($d['user']) . '" autocomplete="off"></label>
<label>Password' . ($id !== '' ? ' (vuota = invariata)' : '') . ' <input type="password" name="password" autocomplete="new-password"' . ($id === '' ? ' required' : '') . '></label></div>
<label>Cartella sul server (facoltativa) <input name="rpath" value="' . h($local ? '' : $d['path']) . '" placeholder="es. backup/server1"></label>
<p class="muted">Senza <code>/</code> iniziale parte dalla cartella iniziale dell\'utente. Viene creata se manca.</p></div>'
                . ($d['jobs'] !== '0' ? '<p class="muted">Backup che la usano: ' . h($d['jobs']) . '. Cambiando server o utente, le copie già fatte restano ma il pannello non le elimina più.</p>' : '') . '
<div class="buttons"><button class="btn primary">Salva e prova</button> <a class="btn" href="/backups/dests">Annulla</a></div></form>' . bk_form_script(),
                ['Backups' => '/backups/dests', $id !== '' ? $d['name'] : 'Nuova destinazione' => '']);
        },

        'POST /backups/dest' => function () {
            $id = post('id');
            if ($id !== '' && !preg_match(RE_BK_ID, $id)) redirect('/backups/dests');
            $type = post('type');
            $f = ['name' => post('name'), 'type' => $type, 'host' => post('host'), 'port' => post('port'), 'user' => post('user'), 'path' => $type === 'local' ? post('lpath') : post('rpath')];
            $in = '';
            foreach ($f as $k => $v) $in .= $k . '=' . preg_replace('/[\x00-\x1f\x7f]/', '', $v) . "\n";
            // La password non va ripulita in silenzio: se contiene caratteri di controllo la rifiuta lo script
            $in .= 'password=' . str_replace(["\r", "\n"], "\x01", (string)($_POST['password'] ?? '')) . "\n";
            $args = ['backup', 'dest-save', (string)current_user()];
            if ($id !== '') $args[] = $id;
            $r = helper($args, $in);
            audit('backup dest-save', $f['name'], $r['ok']);
            if (!$r['ok'] || !preg_match('/^id (\d+)$/m', $r['out'], $m)) {
                $_SESSION['bk_ddraft'] = ['id' => $id, 'f' => $f];
                flash('error', 'Destinazione non salvata.', trim($r['err'] ?: $r['out']));
                redirect('/backups/dest' . ($id !== '' ? '?id=' . $id : ''));
            }
            flash('ok', 'Destinazione salvata.');
            bk_dest_check($m[1]);
        },
        'POST /backups/dest-do' => function () {
            $id = bk_id('/backups/dests');
            switch (post('do')) {
                case 'test': bk_dest_check($id);
                case 'del': run_action('Eliminazione della destinazione', ['backup', 'dest-del', $id]); break;
                case 'trust':
                    if (preg_match('/^([0-9A-F]{2}:){19}[0-9A-F]{2}$/', post('fp')) && run_action('Certificato accettato', ['backup', 'dest-trust', $id, post('fp')])) bk_dest_check($id);
            }
            redirect('/backups/dests');
        },
    ],
];

/** Prova una destinazione e torna all'elenco (o al backup che si stava creando, se la prova è riuscita) */
function bk_dest_check(string $id): never {
    $r = helper(['backup', 'dest-test', $id]);
    audit('backup dest-test', $id, $r['ok']);
    if ($r['ok']) {
        flash('ok', 'Prova riuscita.', trim($r['out']));
        $to = $_SESSION['bk_return'] ?? '/backups/dests'; unset($_SESSION['bk_return']);
        redirect($to);
    }
    if ($r['code'] === 4 && preg_match('/^impronta ([0-9A-F:]{59})$/m', $r['out'], $m)) $_SESSION['bk_cert'] = ['id' => $id, 'fp' => $m[1]];
    else flash('error', 'Prova non riuscita.', trim($r['err'] ?: $r['out']));
    redirect('/backups/dests');
}
