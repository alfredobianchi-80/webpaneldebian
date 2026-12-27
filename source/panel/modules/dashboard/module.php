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
            page('Stato del server', ($bk > 0 ? '<div class="flash error"><strong>Backup attivi con l\'ultima esecuzione non riuscita: ' . $bk . '.</strong> '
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
