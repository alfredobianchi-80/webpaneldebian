<?php
/** Modulo: container e app Docker Compose (docker-admin.sh) */
declare(strict_types=1);
require_once __DIR__ . '/templates.php';

const RE_APP = '/^[a-z0-9][a-z0-9_-]{0,31}$/';
const RE_CT = '/^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$/';
const DOCKER_EXAMPLE = "services:\n  web:\n    image: nginx:alpine\n    restart: unless-stopped\n    ports:\n      - \"8080:80\"\n    volumes:\n      - ./html:/usr/share/nginx/html:ro\n";

function dk_containers(): array {
    $out = [];
    foreach (helper_rows(['docker', 'ps']) as $r) {
        $out[$r[0]] = ['name' => $r[0], 'image' => $r[1] ?? '', 'state' => $r[2] ?? '', 'status' => $r[3] ?? '',
                       'app' => $r[4] ?? '', 'ports' => $r[5] ?? '', 'cpu' => '', 'mem' => ''];
    }
    return $out;
}
function dk_with_stats(array $cts): array {
    foreach (helper_rows(['docker', 'stats']) as $r) {
        if (isset($cts[$r[0]])) { $cts[$r[0]]['cpu'] = $r[1] ?? ''; $cts[$r[0]]['mem'] = $r[2] ?? ''; }
    }
    return $cts;
}
function dk_apps(): array {
    $out = [];
    foreach (helper_rows(['docker', 'app-list']) as $r) {
        [$run, $tot] = array_map('intval', explode('/', $r[1] ?? '0/0') + [1 => 0]);
        $out[$r[0]] = ['name' => $r[0], 'run' => $run, 'total' => $tot, 'ports' => array_filter(explode(' ', $r[2] ?? ''))];
    }
    return $out;
}
function dk_app_param(): string {
    $n = strtolower($_POST['name'] ?? $_GET['name'] ?? '');
    if (!preg_match(RE_APP, $n)) { flash('error', 'Nome app non valido.'); redirect('/docker'); }
    return $n;
}
function dk_compose(): string {
    $c = str_replace("\r\n", "\n", (string)($_POST['compose'] ?? ''));
    return rtrim($c) . "\n";
}
/** Porte locali (127.0.0.1:8080 -> 8080) con il link per creare un sito che le pubblica */
function dk_port_links(array $ports): string {
    $html = [];
    foreach ($ports as $p) {
        $n = preg_replace('/^.*:/', '', $p);
        $html[] = '<code>' . h($p) . '</code>' . (preg_match('/^[0-9]+$/', $n) && can_route('GET /sites/new')
            ? ' <a class="small" href="/sites/new?proxy=' . h($n) . '" title="Crea un sito che inoltra a questa porta">pubblica</a>' : '');
    }
    return implode('<br>', $html);
}
function dk_state(string $state): string {
    return match ($state) {
        'running' => '<span class="badge ok">attivo</span>',
        'exited', 'created' => '<span class="badge off">fermo</span>',
        'restarting' => '<span class="badge">riavvio</span>',
        'paused' => '<span class="badge">in pausa</span>',
        default => '<span class="badge">' . h($state) . '</span>',
    };
}
function dk_ct_buttons(array $c, string $back): string {
    $f = ['c' => $c['name'], 'back' => $back];
    $running = $c['state'] === 'running';
    return ($running
            ? button_form('/docker/ct', $f + ['do' => 'restart'], 'Riavvia', 'small')
              . button_form('/docker/ct', $f + ['do' => 'stop'], 'Ferma', 'small warn', 'Fermare ' . $c['name'] . '?')
            : button_form('/docker/ct', $f + ['do' => 'start'], 'Avvia', 'small primary')
              . ($c['app'] === '' ? button_form('/docker/ct', $f + ['do' => 'rm'], 'Elimina', 'small danger', 'Eliminare il container ' . $c['name'] . '?') : ''))
        . '<a class="btn small" href="/docker/logs?c=' . h(urlencode($c['name'])) . '">Log</a>';
}
function dk_ct_table(array $cts, string $back, bool $showApp = true): string {
    $rows = '';
    foreach ($cts as $c) {
        $rows .= '<tr><td><b>' . h($c['name']) . '</b><br><small class="muted">' . h($c['image']) . '</small></td>'
            . '<td>' . dk_state($c['state']) . '<br><small class="muted">' . h($c['status']) . '</small></td>'
            . ($showApp ? '<td>' . ($c['app'] !== '' ? '<a href="/docker/app?name=' . h(urlencode($c['app'])) . '">' . h($c['app']) . '</a>' : '<span class="muted">—</span>') . '</td>' : '')
            . '<td><small>' . h(str_replace(', ', "\n", $c['ports'])) . '</small></td>'
            . '<td>' . h($c['cpu']) . '</td><td><small>' . h($c['mem']) . '</small></td>'
            . '<td class="actions">' . dk_ct_buttons($c, $back) . '</td></tr>';
    }
    if ($rows === '') return '<p class="muted">Nessun container.</p>';
    return '<table><tr><th>Container</th><th>Stato</th>' . ($showApp ? '<th>App</th>' : '')
        . '<th>Porte</th><th>CPU</th><th>Memoria</th><th></th></tr>' . $rows . '</table>';
}
function dk_rules(): string {
    $local = (server_info()['docker_local'] ?? 'yes') === 'yes';
    return '<p class="muted">Il file viene controllato prima di salvarlo: non sono ammessi <code>privileged</code>, <code>cap_add</code>, '
        . '<code>devices</code>, rete o processi <code>host</code>, <code>env_file</code>, cartelle montate fuori dalla cartella dell\'app'
        . ($local ? ' e porte pubblicate su indirizzi diversi da <code>127.0.0.1</code>' : '') . '. '
        . 'I percorsi relativi (<code>./dati</code>) sono dentro la cartella dell\'app.</p>';
}

/** Divide la riga di comando in argomenti (spazi, "virgolette" e 'apici') */
function dk_split(string $line): ?array {
    $args = []; $cur = ''; $has = false; $q = '';
    $n = strlen($line);
    for ($i = 0; $i < $n; $i++) {
        $c = $line[$i];
        if ($q !== '') {
            if ($c === $q) { $q = ''; continue; }
            if ($c === '\\' && $q === '"' && $i + 1 < $n) { $cur .= $line[++$i]; continue; }
            $cur .= $c; continue;
        }
        if ($c === '"' || $c === "'") { $q = $c; $has = true; continue; }
        if ($c === ' ' || $c === "\t") { if ($has) { $args[] = $cur; $cur = ''; $has = false; } continue; }
        $cur .= $c; $has = true;
    }
    if ($q !== '') return null;
    if ($has) $args[] = $cur;
    return $args;
}
/** Console: ultimi comandi e ultimo risultato, tenuti nella sessione */
function dk_console_card(): string {
    if (!can_do('/docker/cmd')) return '';
    $last = $_SESSION['docker_console'] ?? null;
    $hist = $_SESSION['docker_history'] ?? [];
    $dl = '';
    foreach ($hist as $c) $dl .= '<option value="' . h($c) . '">';
    $out = '';
    if ($last) {
        $out = '<p>' . ($last['ok'] ? '<span class="badge ok">eseguito</span>' : '<span class="badge off">errore ' . h((string)$last['code']) . '</span>')
            . ' <small class="muted">' . h($last['time']) . '</small></p><pre class="log">' . h($last['out'] !== '' ? $last['out'] : '(nessun output)') . '</pre>';
    }
    return '<section class="card" id="console"><h2>Console</h2>
<form method="post" action="/docker/cmd" class="console" data-busy>' . csrf_field() . '
<span class="prompt">docker</span><input name="cmd" list="dk-hist" required autocomplete="off" spellcheck="false" placeholder="ps -a" value="' . h($last['cmd'] ?? '') . '">
<datalist id="dk-hist">' . $dl . '</datalist><button class="btn primary">Esegui</button></form>
<p class="muted">Ammessi: ps, images, inspect, logs (senza -f), stats, top, port, diff, version, info, start, stop, restart, pause, unpause, kill, rm, rmi, rename, pull, tag,
exec (solo container non privilegiati) e i sottocomandi container, image, network, volume, system df. Nessuna shell: <code>|</code>, <code>&gt;</code> e <code>;</code> sono testo.
Ogni comando si ferma dopo 60 secondi.</p>' . $out . '</section>';
}

return [
    'id' => 'docker', 'title' => 'Docker', 'path' => '/docker', 'order' => 35,
    'enabled' => fn() => (server_info()['docker'] ?? 'no') === 'yes',
    'access' => [
        'GET /docker' => 'docker.view', 'POST /docker/cmd' => 'docker.manage', 'POST /docker/app-add' => 'docker.manage',
        'GET /docker/app' => 'docker.view', 'POST /docker/app-edit' => 'docker.manage', 'POST /docker/app-do' => 'docker.manage',
        'POST /docker/app-del' => 'docker.manage', 'POST /docker/ct' => 'docker.manage', 'GET /docker/logs' => 'docker.view',
        'POST /docker/prune' => 'docker.manage',
    ] + TPL_ACCESS,
    'routes' => tpl_routes() + [
        'GET /docker' => function () {
            $apps = dk_apps();
            $arows = '';
            foreach ($apps as $a) {
                $f = ['name' => $a['name'], 'back' => ''];
                $state = $a['total'] === 0 ? '<span class="badge off">non avviata</span>'
                    : ($a['run'] === $a['total'] ? '<span class="badge ok">attiva</span>'
                    : ($a['run'] === 0 ? '<span class="badge off">ferma</span>' : '<span class="badge">parziale</span>'));
                $fstate = $a['total'] === 0 ? 'new' : ($a['run'] === $a['total'] ? 'on' : ($a['run'] === 0 ? 'off' : 'part'));
                $arows .= '<tr' . filter_row(['app' => $a['name'], 'stato' => $fstate] + bk_col_values('docker', $a['name'])) . '><td><a href="/docker/app?name=' . h(urlencode($a['name'])) . '"><b>' . h($a['name']) . '</b></a></td>'
                    . '<td>' . $state . ' <small class="muted">' . $a['run'] . '/' . $a['total'] . '</small></td>'
                    . '<td>' . (dk_port_links($a['ports']) ?: '<span class="muted">—</span>') . '</td>' . bk_col('docker', $a['name']) . '<td class="actions">'
                    . ($a['run'] > 0
                        ? button_form('/docker/app-do', $f + ['do' => 'restart'], 'Riavvia', 'small')
                          . button_form('/docker/app-do', $f + ['do' => 'stop'], 'Ferma', 'small warn', 'Fermare ' . $a['name'] . '?')
                        : button_form('/docker/app-do', $f + ['do' => 'up'], 'Avvia', 'small primary'))
                    . button_form('/docker/app-do', $f + ['do' => 'update'], 'Aggiorna', 'small', 'Scaricare le nuove immagini e ricreare i container di ' . $a['name'] . '?')
                    . '</td></tr>';
            }
            if ($arows === '') $arows = '<tr><td colspan="5" class="muted">Nessuna app.</td></tr>';
            $irows = '';
            foreach (helper_rows(['docker', 'images']) as $r) {
                $irows .= '<tr><td>' . h($r[0]) . '</td><td>' . h($r[2] ?? '') . '</td><td class="muted">' . h($r[3] ?? '') . '</td></tr>';
            }
            if ($irows === '') $irows = '<tr><td colspan="3" class="muted">Nessuna immagine.</td></tr>';
            $local = (server_info()['docker_local'] ?? 'yes') === 'yes';
            // Valori della creazione non riuscita, da correggere e rinviare
            $draft = ($_SESSION['docker_draft'] ?? []) + ['name' => '', 'compose' => '', 'up' => false];
            unset($_SESSION['docker_draft']);
            page('Docker', dk_tabs('/docker') . '
<div class="grid2 wide-left">
<section class="card"><h2>App</h2>
' . ($apps ? filter_bar('dk-apps', [
                ['key' => 'app', 'label' => 'App', 'type' => 'text', 'placeholder' => 'es. gitea'],
                ['key' => 'stato', 'label' => 'Stato', 'type' => 'multi', 'options' => ['on' => 'attiva', 'part' => 'parziale', 'off' => 'ferma', 'new' => 'non avviata']],
                ...bk_col_filters(),
            ]) : '') . '<table id="dk-apps"><tr><th>App</th><th>Stato</th><th>Porte</th>' . bk_col_head() . '<th></th></tr>' . $arows . '</table>'
                . ($local && can_route('GET /sites/new') ? '<p class="muted">Le porte dei container sono raggiungibili solo da questo server (<code>127.0.0.1</code>). '
                    . 'Per renderle accessibili usa «pubblica»: crea un sito, anche con HTTPS, che inoltra alla porta.</p>' : '') . '</section>' . only('/docker/app-add', '
<section class="card"><h2>Nuova app</h2>
<form method="post" action="/docker/app-add" data-busy>' . csrf_field() . '
<label>Nome <input name="name" pattern="[a-z0-9][a-z0-9_\-]{0,31}" required placeholder="es. gitea" value="' . h($draft['name']) . '"></label>
' . tpl_select() . '
<label>File compose <textarea name="compose" id="dk-compose" rows="12" spellcheck="false" required placeholder="' . h(DOCKER_EXAMPLE) . '">' . h($draft['compose']) . '</textarea></label>
<label class="check"><input type="checkbox" name="up" value="1"' . ($draft['up'] ? ' checked' : '') . '> Avvia subito (scarica le immagini)</label>
<div class="buttons"><button class="btn primary">Crea</button> <button type="button" class="btn" data-clear>Svuota valori</button></div></form></section>' . asset_script('templates.js')) . '</div>
<section class="card"><h2>Container</h2>' . dk_ct_table(dk_with_stats(dk_containers()), '') . '</section>
<section class="card"><h2>Immagini</h2>
<table><tr><th>Immagine</th><th>Dimensione</th><th>Creata</th></tr>' . $irows . '</table>
<div class="buttons">' . button_form('/docker/prune', [], 'Elimina immagini non usate', 'warn', 'Eliminare le immagini non usate da nessun container?') . '</div></section>'
                . dk_console_card());
        },

        'POST /docker/cmd' => function () {
            $line = trim(preg_replace('/^\s*docker\s+/', '', post('cmd')));
            $args = dk_split($line);
            if ($line === '' || $args === null || count($args) === 0 || count($args) > 40 || strlen($line) > 4000 || preg_match('/[\r\n]/', $line)) {
                flash('error', 'Comando non valido (virgolette non chiuse o troppo lungo).'); redirect('/docker#console');
            }
            $r = helper(array_merge(['docker', 'cmd'], $args));
            audit('docker cmd', $line, $r['ok']);
            $out = trim($r['out'] . ($r['err'] !== '' ? "\n" . $r['err'] : ''));
            if (strlen($out) > 200000) $out = substr($out, 0, 200000) . "\n… (output troncato)";
            $_SESSION['docker_console'] = ['cmd' => $line, 'ok' => $r['ok'], 'code' => $r['code'], 'out' => $out, 'time' => date('H:i:s')];
            $hist = array_values(array_diff($_SESSION['docker_history'] ?? [], [$line]));
            array_unshift($hist, $line);
            $_SESSION['docker_history'] = array_slice($hist, 0, 20);
            redirect('/docker#console');
        },

        'POST /docker/app-add' => function () {
            $raw = strtolower(trim((string)($_POST['name'] ?? '')));
            $compose = dk_compose();
            // In caso di errore il modulo viene ripresentato con i valori inseriti
            $back = function () use ($raw, $compose): never {
                $_SESSION['docker_draft'] = ['name' => substr($raw, 0, 64), 'compose' => substr($compose, 0, 262144), 'up' => post('up') === '1'];
                redirect('/docker');
            };
            if (!preg_match(RE_APP, $raw)) { flash('error', 'Nome app non valido: lettere minuscole, numeri, - e _ (max 32).'); $back(); }
            $name = $raw;
            if (strlen($compose) > 262144) { flash('error', 'File compose troppo grande.'); $back(); }
            if (!run_action("Creazione app $name", ['docker', 'app-add', $name], $compose)) $back();
            if (post('up') === '1') run_action("Avvio app $name", ['docker', 'app-up', $name]);
            redirect('/docker/app?name=' . urlencode($name));
        },

        'GET /docker/app' => function () {
            $name = dk_app_param();
            // Il file compose può contenere password: si legge solo se si può modificare
            $compose = can_do('/docker/app-edit');
            $show = $compose ? helper(['docker', 'app-show', $name]) : ['ok' => isset(dk_apps()[$name]), 'out' => ''];
            if (!$show['ok']) { flash('error', "L'app $name non esiste."); redirect('/docker'); }
            $cts = array_filter(dk_with_stats(dk_containers()), fn($c) => $c['app'] === $name);
            $app = dk_apps()[$name] ?? ['run' => 0, 'total' => 0, 'ports' => []];
            $logs = helper(['docker', 'app-logs', $name, '200']);
            $f = ['name' => $name, 'back' => $name];
            page($name, '
<section class="card"><h2>Container</h2>' . dk_ct_table($cts, $name, false)
                . ($app['ports'] ? '<p>Porte: ' . dk_port_links($app['ports']) . '</p>' : '') . '
<div class="buttons">'
                . button_form('/docker/app-do', $f + ['do' => 'up'], $app['run'] > 0 ? 'Applica il file compose' : 'Avvia', 'primary')
                . ($app['run'] > 0 ? button_form('/docker/app-do', $f + ['do' => 'restart'], 'Riavvia')
                    . button_form('/docker/app-do', $f + ['do' => 'stop'], 'Ferma', 'warn', "Fermare $name?") : '')
                . button_form('/docker/app-do', $f + ['do' => 'update'], 'Aggiorna immagini', '', "Scaricare le nuove immagini e ricreare i container di $name?")
                . '<a class="btn" href="/files/view?e=' . h(rawurlencode('docker:' . $name)) . '">File</a></div></section>
' . ($compose ? '<div class="grid2">
<section class="card"><h2>File compose</h2>
<form method="post" action="/docker/app-edit" data-busy>' . csrf_field() . '<input type="hidden" name="name" value="' . h($name) . '">
<textarea name="compose" rows="18" spellcheck="false" required>' . h($show['out']) . '</textarea>
' . dk_rules() . '
<button class="btn primary">Salva' . ($app['run'] > 0 ? ' e applica' : '') . '</button></form></section>
<section class="card"><h2>Elimina app</h2>
<p>Cartella: <code>' . h(cfg('docker_apps_dir', '/opt/docker-apps') . '/' . $name) . '</code>
<a class="btn small" href="/files/view?e=' . h(rawurlencode('docker:' . $name)) . '">Apri nel file manager</a></p>
<details class="danger-zone"><summary>Elimina ' . h($name) . '</summary>
<form method="post" action="/docker/app-del" data-confirm="Eliminare l\'app ' . h($name) . '?" data-busy>' . csrf_field() . '
<input type="hidden" name="name" value="' . h($name) . '">
<label class="check"><input type="checkbox" name="data" value="1"> Elimina anche volumi e cartella con i dati</label>
<p class="muted">Senza questa scelta i container vengono eliminati, mentre volumi e cartella restano (la cartella viene spostata in <code>.eliminate</code>).</p>
<button class="btn danger">Elimina</button></form></details></section></div>' : '') . bk_card('docker', $name) . '
<section class="card"><h2>Log <small>(ultime 200 righe)</small></h2>
<pre class="log">' . h(trim($logs['ok'] ? $logs['out'] : $logs['err']) ?: '(nessuna riga)') . '</pre></section>',
                ['Docker' => '/docker', $name => '']);
        },

        'POST /docker/app-edit' => function () {
            $name = dk_app_param();
            $compose = dk_compose();
            if (strlen($compose) > 262144) { flash('error', 'File compose troppo grande.'); redirect('/docker/app?name=' . urlencode($name)); }
            run_action("File compose di $name", ['docker', 'app-edit', $name], $compose);
            redirect('/docker/app?name=' . urlencode($name));
        },

        'POST /docker/app-do' => function () {
            $name = dk_app_param();
            $labels = ['up' => 'Avvio', 'stop' => 'Arresto', 'restart' => 'Riavvio', 'update' => 'Aggiornamento'];
            $do = post('do');
            if (isset($labels[$do])) run_action($labels[$do] . " app $name", ['docker', 'app-' . $do, $name]);
            redirect(post('back') !== '' ? '/docker/app?name=' . urlencode($name) : '/docker');
        },

        'POST /docker/app-del' => function () {
            $name = dk_app_param();
            $args = ['docker', 'app-del', $name];
            if (post('data') === '1') $args[] = '--data';
            if (!run_action("Eliminazione app $name", $args)) redirect('/docker/app?name=' . urlencode($name));
            redirect('/docker');
        },

        'POST /docker/ct' => function () {
            $c = post('c'); $do = post('do'); $back = strtolower(post('back'));
            $labels = ['start' => 'Avvio', 'stop' => 'Arresto', 'restart' => 'Riavvio', 'rm' => 'Eliminazione'];
            if (preg_match(RE_CT, $c) && isset($labels[$do])) run_action($labels[$do] . " container $c", ['docker', $do, $c]);
            redirect(preg_match(RE_APP, $back) ? '/docker/app?name=' . urlencode($back) : '/docker');
        },

        'GET /docker/logs' => function () {
            $c = get('c');
            if (!preg_match(RE_CT, $c)) { flash('error', 'Container non valido.'); redirect('/docker'); }
            $logs = helper(['docker', 'logs', $c, '500']);
            page($c, '<section class="card"><h2>Log <small>(ultime 500 righe)</small></h2>
<pre class="log">' . h(trim($logs['ok'] ? $logs['out'] : $logs['err']) ?: '(nessuna riga)') . '</pre></section>',
                ['Docker' => '/docker', $c => '']);
        },

        'POST /docker/prune' => function () {
            run_action('Pulizia immagini', ['docker', 'image-prune']);
            redirect('/docker');
        },
    ],
];
