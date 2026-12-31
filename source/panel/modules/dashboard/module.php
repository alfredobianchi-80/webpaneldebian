<?php
/** Modulo: pagina iniziale con lo stato del server */
declare(strict_types=1);

/** Servizi mostrati nella pagina Stato (gli stessi ammessi dall'helper) */
function dash_services(): array {
    $services = ['apache2' => 'Web server', 'mariadb' => 'Database', 'postfix' => 'Posta (SMTP)',
                 'dovecot' => 'Posta (IMAP/POP3)', 'opendkim' => 'DKIM', 'fail2ban' => 'Fail2ban',
                 'ssh' => 'SSH', 'webmin' => 'Webmin', 'pure-ftpd-mysql' => 'FTP', 'docker' => 'Docker', 'pdns' => 'DNS', 'server-panel' => 'Pannello'];
    foreach (glob('/etc/php/*/fpm') as $d) $services['php' . basename(dirname($d)) . '-fpm'] = 'PHP ' . basename(dirname($d));
    return $services;
}
/** Servizi che non si fermano dal pannello: senza di loro il pannello o SSH non sono raggiungibili */
const DASH_NO_STOP = ['apache2', 'ssh', 'server-panel'];
/** Conseguenze dell'arresto, mostrate nella conferma */
const DASH_STOP_WARN = ['mariadb' => 'Siti, posta, FTP e DNS che usano il database smetteranno di funzionare.',
                        'postfix' => 'La posta non verrà più ricevuta né inviata.', 'dovecot' => 'Le caselle non saranno raggiungibili.',
                        'pdns' => 'I domini gestiti da questo server non verranno più risolti.', 'docker' => 'Tutti i container verranno fermati.'];

/** Riquadro in cima alla pagina: sistema operativo, processore, aggiornamenti, data e ora (sys-admin.sh overview) */
function dash_overview(): string {
    $i = []; $pkgs = [];
    foreach (helper_rows(['overview']) as $r) {
        if ($r[0] === 'pkg') $pkgs[] = array_pad($r, 5, ''); else $i[$r[0]] = $r;
    }
    if (!isset($i['os'])) return '';
    $v = fn(string $k) => $i[$k][1] ?? '';
    $cores = (int)$v('cores'); $threads = (int)$v('threads');
    $cpu = h($v('cpu') !== '' ? $v('cpu') : 'modello non disponibile') . '<br><small class="muted">' . ($cores === 1 ? '1 core' : $cores . ' core')
        . ($threads !== $cores ? ', ' . $threads . ' thread' : '') . ', ' . h($v('arch')) . '</small>';
    // Data e ora con il fuso del server, che può essere diverso da quello del browser
    preg_match('/^([+-])(\d\d)(\d\d)$/', $v('offset'), $m);
    $off = $m ? ($m[1] === '-' ? -1 : 1) * ((int)$m[2] * 3600 + (int)$m[3] * 60) : 0;
    $local = (int)$v('time') + $off;
    $clock = '<span id="dash-clock" data-t="' . $local . '">' . gmdate('d/m/Y H:i:s', $local) . '</span><br><small class="muted">' . h($v('tz'))
        . (['yes' => ', sincronizzata', 'no' => ', <b>non sincronizzata</b>'][$v('ntp')] ?? '') . '</small>';
    $lists = (int)$v('lists');
    $note = $lists ? '<br><small class="muted">elenco dei pacchetti del ' . gmdate('d/m/Y H:i', $lists + $off) . (time() - $lists > 7 * 86400 ? ': <b>da aggiornare</b> con apt update' : '') . '</small>' : '';
    if (!isset($i['updates'])) {
        $upd = '<span class="muted">non disponibile: esegui apt update sul server</span>';
    } elseif (($n = (int)$i['updates'][1]) === 0) {
        $upd = '<span class="badge ok">nessuno</span>' . $note;
    } else {
        $sec = (int)($i['updates'][2] ?? 0);
        usort($pkgs, fn($a, $b) => ($b[4] <=> $a[4]) ?: strcmp($a[1], $b[1]));   // prima quelli di sicurezza
        $rows = '';
        foreach ($pkgs as $p) $rows .= '<tr><td>' . h($p[1]) . ($p[4] === 'yes' ? ' <span class="badge err">sicurezza</span>' : '') . '</td><td>' . h($p[2]) . '</td><td>' . h($p[3]) . '</td></tr>';
        $upd = '<span class="badge off">' . ($n === 1 ? '1 pacchetto' : $n . ' pacchetti') . '</span>' . ($sec ? ' <span class="badge err">' . $sec . ' di sicurezza</span>' : '') . $note
            . '<details class="dash-pkgs"><summary>Elenco</summary><div><table><tr><th>Pacchetto</th><th>Installata</th><th>Nuova</th></tr>' . $rows . '</table></div></details>';
    }
    return '<section class="card dash-info"><dl>
<div><dt>Sistema operativo</dt><dd>' . h($v('os')) . ($v('os_version') !== '' ? ' <small>(' . h($v('os_version')) . ')</small>' : '') . '<br><small class="muted">kernel ' . h($v('kernel')) . '</small></dd></div>
<div><dt>Processore</dt><dd>' . $cpu . '</dd></div>
<div><dt>Pacchetti da aggiornare</dt><dd>' . $upd . '</dd></div>
<div><dt>Data e ora di sistema</dt><dd>' . $clock . '</dd></div></dl></section>
<script nonce="' . csp_nonce() . '">
(function () {
  var c = document.getElementById("dash-clock"), t = parseInt(c.getAttribute("data-t"), 10) * 1000, start = performance.now();
  function p(n) { return ("0" + n).slice(-2); }
  setInterval(function () {
    var d = new Date(t + performance.now() - start);   // già nell\'ora del server: si legge come UTC
    c.textContent = p(d.getUTCDate()) + "/" + p(d.getUTCMonth() + 1) + "/" + d.getUTCFullYear() + " " + p(d.getUTCHours()) + ":" + p(d.getUTCMinutes()) + ":" + p(d.getUTCSeconds());
  }, 1000);
})();
</script>';
}

return [
    'id' => 'dashboard', 'title' => 'Stato', 'path' => '/', 'order' => 10,
    'access' => [
        'GET /' => ['dashboard.view', 'services.control'], 'POST /service' => 'services.control',
    ],
    'routes' => [
        'GET /' => function () {
            $rows = '';
            foreach (dash_services() as $svc => $label) {
                // Servizi non installati: non vengono mostrati
                $p = [];
                foreach (explode("\n", (string)shell_exec('systemctl show -p LoadState -p ActiveState -p CanReload -p UnitFileState '
                    . escapeshellarg($svc . '.service') . ' 2>/dev/null')) as $l) {
                    if (str_contains($l, '=')) { [$k, $v] = explode('=', $l, 2); $p[$k] = trim($v); }
                }
                if (($p['LoadState'] ?? '') !== 'loaded') continue;
                $state = $p['ActiveState'] ?? '';
                $on = $state === 'active';
                $f = ['svc' => $svc];
                $btn = '';
                if ($on) {
                    if (($p['CanReload'] ?? '') === 'yes') $btn .= button_form('/service', $f + ['do' => 'reload'], 'Ricarica', 'small');
                    $btn .= button_form('/service', $f + ['do' => 'restart'], 'Riavvia', 'small', "Riavviare $label ($svc)?");
                    if (!in_array($svc, DASH_NO_STOP, true)) {
                        $btn .= button_form('/service', $f + ['do' => 'stop'], 'Ferma', 'small warn',
                            "Fermare $label ($svc)?" . (isset(DASH_STOP_WARN[$svc]) ? ' ' . DASH_STOP_WARN[$svc] : ''));
                    }
                } elseif ($state !== 'activating' && $state !== 'deactivating') {
                    $btn .= button_form('/service', $f + ['do' => 'start'], 'Avvia', 'small primary');
                }
                $boot = ($p['UnitFileState'] ?? '') === 'enabled' ? '' : ' <small class="muted">(non parte all\'avvio)</small>';
                $rows .= '<tr><td>' . h($label) . '</td><td><code>' . h($svc) . '</code></td><td>'
                    . badge($on, 'attivo', $state === 'failed' ? 'in errore' : ($state === 'inactive' ? 'fermo' : $state)) . $boot
                    . '</td><td class="actions">' . $btn . '</td></tr>';
            }
            $load = sys_getloadavg() ?: [0, 0, 0];
            $up = (int)explode(' ', (string)@file_get_contents('/proc/uptime'))[0];
            $mem = [];
            foreach (file('/proc/meminfo') ?: [] as $l) if (preg_match('/^(\w+):\s+(\d+)/', $l, $m)) $mem[$m[1]] = (int)$m[2];
            $memUsed = isset($mem['MemTotal']) ? 100 - round(100 * ($mem['MemAvailable'] ?? 0) / $mem['MemTotal']) : 0;
            $tiles = '';
            $seen = [];
            // Lo spazio dei dischi arriva dall'helper (root): il pannello ha
            // open_basedir e non può leggere /, /home/web e /var/vmail da solo.
            foreach (helper_rows(['disk-usage']) as $r) {
                if (count($r) < 4) continue;
                [$dev, $label, $tot, $free] = $r;
                // un riquadro per ogni disco: siti e posta spesso stanno sullo stesso filesystem
                if (isset($seen[$dev])) continue;
                $seen[$dev] = true;
                $tot = (float)$tot; $free = (float)$free;
                if (!$tot) continue;
                $pct = round(100 * ($tot - $free) / $tot);
                $tiles .= '<div class="tile"><span>' . h($label) . '</span><b>' . $pct . '%</b><small>'
                    . round($free / 1073741824, 1) . ' GB liberi</small>' . usage_bar($pct) . '</div>';
            }
            $sites = count(glob(cfg('sites_meta_dir', '/etc/server-setup/sites') . '/*.conf'));
            $info = server_info();
            $mailDomains = ($info['mail'] ?? 'no') === 'yes' ? count(helper_rows(['mail-domain-list'])) : '-';
            $manage = can('*') ? 'gestisci' : 'vedi';
            $bk = can_route('GET /backups') ? bk_status()['failed'] : 0;
            $sc = can_route('GET /schedules') ? sc_status()['failed'] : 0;
            page('Stato del server', dash_overview() . ($sc > 0 ? '<div class="flash error"><strong>Script pianificati con l\'ultima esecuzione non riuscita: ' . $sc . '.</strong> '
                . '<a href="/schedules?f_esito=fail,timeout">Vedi quali</a></div>' : '') . ($bk > 0 ? '<div class="flash error"><strong>Backup attivi con l\'ultima esecuzione non riuscita: ' . $bk . '.</strong> '
                . '<a href="/backups/jobs?f_esito=fail,aborted">Vedi quali</a></div>' : '') . '
<div class="tiles">
<div class="tile"><span>Carico</span><b>' . h(number_format($load[0], 2)) . '</b><small>' . h(number_format($load[1], 2) . ' / ' . number_format($load[2], 2)) . '</small></div>
<div class="tile"><span>Memoria</span><b>' . $memUsed . '%</b>' . usage_bar($memUsed) . '</div>
<div class="tile"><span>Acceso da</span><b>' . floor($up / 86400) . ' g</b><small>' . gmdate('H:i', $up % 86400) . ' h</small></div>
<div class="tile"><span>Siti</span><b>' . $sites . '</b><small>' . link_if('/sites', $manage, '', '') . '</small></div>
<div class="tile"><span>Domini di posta</span><b>' . h((string)$mailDomains) . '</b><small>' . link_if('/mail', $manage, '', '') . '</small></div>
' . $tiles . '
</div>
<section class="card"><h2>Servizi</h2><table><tr><th>Servizio</th><th>Nome</th><th>Stato</th><th></th></tr>' . $rows . '</table>
<p class="muted">«Ricarica» rilegge la configurazione senza interrompere le connessioni. Web server, SSH e pannello
non si possono fermare da qui, perché il pannello o l\'accesso remoto non sarebbero più raggiungibili.</p></section>');
        },

        'POST /service' => function () {
            $svc = post('svc'); $do = post('do');
            $labels = ['start' => 'Avvio', 'stop' => 'Arresto', 'restart' => 'Riavvio', 'reload' => 'Ricarica'];
            $services = dash_services();
            if (!isset($services[$svc], $labels[$do])) { flash('error', 'Servizio o azione non validi.'); redirect('/'); }
            if ($do === 'stop' && in_array($svc, DASH_NO_STOP, true)) { flash('error', "$svc non si può fermare dal pannello."); redirect('/'); }
            run_action($labels[$do] . ' di ' . $services[$svc], ['service', $do, $svc]);
            redirect('/');
        },
    ],
];
