<?php
/** Modulo: database MariaDB e relativi utenti, anche non legati a un sito (db-admin.sh) */
declare(strict_types=1);

const RE_DB = '/^[a-z0-9_]{1,64}$/';
const RE_DBUSER = '/^[a-z0-9_]{1,32}$/';

function db_list(): array {
    $out = [];
    foreach (helper_rows(['db', 'db-list']) as $r) {
        $out[$r[0]] = ['name' => $r[0], 'mb' => $r[1] ?? '0', 'tables' => $r[2] ?? '0', 'site' => $r[3] ?? ''];
    }
    return $out;
}
/** utente => ['dbs' => [...], 'nets' => [...]] (reti da cui può collegarsi dall'esterno) */
function db_users(string $db = ''): array {
    $out = [];
    $list = fn(string $v) => $v === '-' ? [] : array_values(array_filter(explode(' ', $v)));
    foreach (helper_rows($db !== '' ? ['db', 'user-list', $db] : ['db', 'user-list']) as $r) {
        $out[$r[0]] = ['dbs' => $list($r[1] ?? ''), 'nets' => $list($r[2] ?? '-')];
    }
    return $out;
}
/** Prefisso dei database di un sito (come db_name_for in lib/web.sh) */
function db_site_prefix(string $fqdn): string {
    return substr(str_replace(['.', '-'], '_', $fqdn), 0, 64);
}
function db_remote(): bool { return (server_info()['db_remote'] ?? 'no') === 'yes'; }
/** Reti dell'utente: elenco con pulsante per toglierle e modulo per aggiungerne */
function db_user_nets(string $user, array $nets, string $back): string {
    $html = '';
    foreach ($nets as $n) {
        $html .= '<span class="tag">' . h($n) . ' '
            . button_form('/db/host-del', ['user' => $user, 'net' => $n, 'back' => $back], '×', 'small link', "Togliere a $user l'accesso da $n?") . '</span> ';
    }
    if ($html === '') $html = '<span class="muted">solo locale</span> ';
    if (!db_remote() || !can_do('/db/host-add')) return $html;
    return $html . '<details class="inline-details"><summary class="btn small">+ rete</summary>'
        . '<form method="post" action="/db/host-add">' . csrf_field()
        . '<input type="hidden" name="user" value="' . h($user) . '"><input type="hidden" name="back" value="' . h($back) . '">'
        . '<input name="net" required placeholder="es. 203.0.113.10 o 192.168.1.0/24">'
        . '<button class="btn small primary">Permetti</button></form></details>';
}
function db_param(): string {
    $n = strtolower($_POST['name'] ?? $_GET['name'] ?? '');
    if (!preg_match(RE_DB, $n)) { flash('error', 'Nome database non valido.'); redirect('/db'); }
    return $n;
}
function db_back(string $name = ''): never { redirect($name !== '' ? '/db/view?name=' . urlencode($name) : '/db'); }
function db_password(): array {
    $p = (string)($_POST['password'] ?? '');
    if ($p !== '') return [$p, false];
    $alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    for ($i = 0; $i < 20; $i++) $p .= $alphabet[random_int(0, strlen($alphabet) - 1)];
    return [$p, true];
}
function db_password_ok(string $p): bool {
    if (strlen($p) < 10 || str_contains($p, "'") || str_contains($p, '\\')) {
        flash('error', 'Password non valida: almeno 10 caratteri, senza apici né barre rovesciate.');
        return false;
    }
    return true;
}
function db_pma_link(): string {
    if (!can('databases.manage')) return '';
    $info = server_info();
    if (($info['pma'] ?? 'no') !== 'yes') return '';
    $url = 'http://' . ($_SERVER['SERVER_ADDR'] ?? '') . ($info['pma_alias'] ?? '/phpmyadmin');
    return '<a class="btn" href="' . h($url) . '" target="_blank" rel="noopener">Apri phpMyAdmin ↗</a>';
}
function db_user_actions(string $user, string $back): string {
    return only('/db/user-passwd', '<details class="inline-details"><summary class="btn small">Password</summary>'
        . '<form method="post" action="/db/user-passwd">' . csrf_field()
        . '<input type="hidden" name="user" value="' . h($user) . '"><input type="hidden" name="back" value="' . h($back) . '">'
        . '<input type="password" name="password" minlength="10" placeholder="vuota = generata" autocomplete="new-password">'
        . '<button class="btn small primary">Imposta</button></form></details>');
}

return [
    'id' => 'databases', 'title' => 'Database', 'path' => '/db', 'order' => 27,
    'access' => [
        'GET /db' => 'databases.view', 'POST /db/add' => 'databases.manage', 'GET /db/view' => 'databases.view', 'POST /db/del' => 'databases.manage',
        'POST /db/user-add' => 'databases.manage', 'POST /db/grant' => 'databases.manage', 'POST /db/revoke' => 'databases.manage',
        'POST /db/user-passwd' => 'databases.manage', 'POST /db/host-add' => 'databases.manage', 'POST /db/host-del' => 'databases.manage',
        'POST /db/user-del' => 'databases.manage',
    ],
    'routes' => [
        'GET /db' => function () {
            $rows = ''; $dbs = db_list();
            foreach ($dbs as $d) {
                $rows .= '<tr' . filter_row(['nome' => $d['name'], 'sito' => $d['site'] !== '' ? $d['site'] : '-', 'dim' => $d['mb']] + bk_col_values('db', $d['name'])) . '><td><a href="/db/view?name=' . h(urlencode($d['name'])) . '"><b>' . h($d['name']) . '</b></a></td>'
                    . '<td>' . h($d['mb']) . ' MB</td><td>' . h($d['tables']) . '</td><td>'
                    . ($d['site'] !== '' ? '<a href="/sites/view?fqdn=' . h(urlencode($d['site'])) . '">' . h($d['site']) . '</a>' : '<span class="muted">indipendente</span>')
                    . '</td>' . bk_col('db', $d['name']) . '</tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="5" class="muted">Nessun database.</td></tr>';
            $urows = '';
            foreach (db_users() as $u => $x) {
                $links = implode(' ', array_map(fn($d) => '<a href="/db/view?name=' . h(urlencode($d)) . '">' . h($d) . '</a>', $x['dbs']));
                $urows .= '<tr><td><b>' . h($u) . '</b></td><td>' . ($links ?: '<span class="muted">nessuno</span>') . '</td>'
                    . '<td>' . db_user_nets($u, $x['nets'], '') . '</td><td class="actions">'
                    . db_user_actions($u, '')
                    . button_form('/db/user-del', ['user' => $u], 'Elimina', 'small danger', "Eliminare l'utente $u?") . '</td></tr>';
            }
            if ($urows === '') $urows = '<tr><td colspan="4" class="muted">Nessun utente.</td></tr>';
            $selSite = strtolower(get('site'));
            $sopts = '<option value="">nessuno (database indipendente)</option>';
            foreach (sites_all() as $fqdn => $s) {
                $sopts .= '<option value="' . h($fqdn) . '"' . ($fqdn === $selSite ? ' selected' : '') . '>' . h($fqdn) . ' → ' . h(db_site_prefix($fqdn)) . '_…</option>';
            }
            $info = server_info();
            $remote = db_remote()
                ? 'Accesso dall\'esterno attivo: <code>' . h($info['db_remote_host'] ?? '') . ':3306</code>'
                  . (($info['db_remote_tls'] ?? 'yes') === 'yes' ? ', solo con TLS' : '') . '. Ogni utente entra solo dalle reti indicate.'
                : 'Gli utenti si collegano solo da questo server (<code>localhost</code>). Per l\'accesso dall\'esterno imposta DB_REMOTE="yes" e lancia <code>db-admin.sh remote-setup</code>.';
            page('Database', '<p>' . db_pma_link() . '</p>
<div class="grid2 wide-left">
<section class="card"><h2>Database</h2>
' . ($dbs ? filter_bar('db-table', [
                ['key' => 'nome', 'label' => 'Nome', 'type' => 'text'],
                ['key' => 'sito', 'label' => 'Sito', 'type' => 'multi', 'options' => filter_options(array_map(fn($d) => $d['site'] !== '' ? $d['site'] : '-', $dbs), ['-' => 'indipendente'])],
                ['key' => 'dim', 'label' => 'Dimensione (MB)', 'type' => 'range'],
                ...bk_col_filters(),
            ]) : '') . '<table id="db-table"><tr><th>Nome</th><th>Dimensione</th><th>Tabelle</th><th>Sito</th>' . bk_col_head() . '</tr>' . $rows . '</table>
<p class="muted">I database di sistema, della posta, dell\'FTP e del DNS non sono mostrati.</p></section>' . only('/db/add', '
<section class="card"><h2>Nuovo database</h2>
<form method="post" action="/db/add" data-busy>' . csrf_field() . '
<label>Sito <select name="site">' . $sopts . '</select></label>
<label>Nome <input name="name" pattern="[a-z0-9_]{1,64}" required placeholder="es. gestionale"></label>
<p class="muted">Con un sito il nome completo è il prefisso del sito seguito da quello che scrivi (es. <code>www_esempio_it_shop</code>).</p>
<label class="check"><input type="checkbox" name="with_user" value="1" checked> Crea anche un utente con lo stesso nome</label>
<label>Password utente (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<p class="muted">Lettere minuscole, numeri e _. Il nome utente è lungo al massimo 32 caratteri.</p>
<button class="btn primary">Crea</button></form></section>') . '</div>
<section class="card"><h2>Utenti</h2>
<table><tr><th>Utente</th><th>Accesso a</th><th>Dalla rete</th><th></th></tr>' . $urows . '</table>
<p class="muted">' . $remote . '</p></section>');
        },

        'POST /db/add' => function () {
            $name = db_param();
            $site = strtolower(post('site'));
            if ($site !== '') {
                if (!preg_match(RE_DOMAIN, $site) || !preg_match('/^[a-z0-9_]{1,40}$/', $name)) { flash('error', 'Sito o nome non validi.'); db_back(); }
                $full = db_site_prefix($site) . '_' . $name;
                if (strlen($full) > 64) { flash('error', "Nome troppo lungo: $full"); db_back(); }
            } else {
                $full = $name;
            }
            $withUser = post('with_user') === '1';
            $pw = ''; $gen = false;
            if ($withUser) {
                if (strlen($full) > 32) { flash('error', "Per creare l'utente con lo stesso nome servono al massimo 32 caratteri ($full ne ha " . strlen($full) . ').'); db_back(); }
                [$pw, $gen] = db_password();
                if (!db_password_ok($pw)) db_back();
            }
            if (!run_action("Creazione database $full", $site !== '' ? ['db', 'db-add', $name, '--site', $site] : ['db', 'db-add', $name])) db_back();
            if ($withUser && run_action("Utente $full", ['db', 'user-add', $full, $full], $pw . "\n") && $gen) {
                flash('ok', "Password generata per l'utente $full: $pw", 'Copiala ora: non verrà più mostrata.');
            }
            db_back($full);
        },

        'GET /db/view' => function () {
            $name = db_param();
            $all = db_list();
            if (!isset($all[$name])) { flash('error', "Il database $name non esiste."); db_back(); }
            $d = $all[$name];
            $users = db_users($name);
            $rows = '';
            foreach ($users as $u => $x) {
                $dbs = $x['dbs'];
                $rows .= '<tr><td><b>' . h($u) . '</b>' . (count($dbs) > 1 ? '<br><small>anche: ' . h(implode(' ', array_diff($dbs, [$name]))) . '</small>' : '')
                    . '</td><td>' . db_user_nets($u, $x['nets'], $name) . '</td><td class="actions">' . db_user_actions($u, $name)
                    . button_form('/db/revoke', ['user' => $u, 'name' => $name], 'Togli accesso', 'small warn', "Togliere a $u l'accesso a $name?")
                    . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="3" class="muted">Nessun utente ha accesso a questo database.</td></tr>';
            $info = server_info();
            $others = '';
            foreach (db_users() as $u => $dbs) if (!isset($users[$u])) $others .= '<option value="' . h($u) . '">' . h($u) . '</option>';
            page($name, '
<div class="grid2">
<section class="card"><h2>Dati</h2>
<dl><dt>Dimensione</dt><dd>' . h($d['mb']) . ' MB</dd><dt>Tabelle</dt><dd>' . h($d['tables']) . '</dd>
<dt>Sito</dt><dd>' . ($d['site'] !== '' ? '<a href="/sites/view?fqdn=' . h(urlencode($d['site'])) . '">' . h($d['site']) . '</a>' : 'nessuno (indipendente)') . '</dd>
<dt>Connessione</dt><dd><code>localhost:3306</code>' . (db_remote() ? '<br>dall\'esterno: <code>' . h($info['db_remote_host'] ?? '') . ':3306</code>'
                    . (($info['db_remote_tls'] ?? 'yes') === 'yes' ? ' (TLS obbligatorio)' : '') : '') . '</dd></dl>
<p>' . db_pma_link() . '</p>
<h2>Utenti con accesso</h2><table><tr><th>Utente</th><th>Dalla rete</th><th></th></tr>' . $rows . '</table></section>' . only('/db/user-add', '
<section class="card"><h2>Nuovo utente</h2>
<form method="post" action="/db/user-add" data-busy>' . csrf_field() . '<input type="hidden" name="name" value="' . h($name) . '">
<label>Nome utente <input name="user" pattern="[a-z0-9_]{1,32}" required></label>
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<button class="btn primary">Crea utente</button></form>'
                . ($others !== '' ? '<h2>Dai accesso a un utente esistente</h2>
<form method="post" action="/db/grant">' . csrf_field() . '<input type="hidden" name="name" value="' . h($name) . '">
<label>Utente <select name="user">' . $others . '</select></label><button class="btn">Dai accesso</button></form>' : '') . '
<details class="danger-zone"><summary>Elimina database</summary>'
                . ($d['site'] !== '' ? '<p class="flash warn">È il database del sito ' . h($d['site']) . ': il sito potrebbe smettere di funzionare.</p>' : '')
                . '<form method="post" action="/db/del" data-confirm="Eliminare il database ' . h($name) . ' con tutti i dati?" data-busy>' . csrf_field()
                . '<input type="hidden" name="name" value="' . h($name) . '"><button class="btn danger">Elimina ' . h($name) . '</button></form></details>
</section>') . '</div>' . bk_card('db', $name), ['Database' => '/db', $name => '']);
        },

        'POST /db/del' => function () {
            $name = db_param();
            run_action("Eliminazione database $name", ['db', 'db-del', $name]);
            db_back();
        },
        'POST /db/user-add' => function () {
            $name = db_param(); $user = strtolower(post('user'));
            if (!preg_match(RE_DBUSER, $user)) { flash('error', 'Nome utente non valido.'); db_back($name); }
            [$pw, $gen] = db_password();
            if (!db_password_ok($pw)) db_back($name);
            if (run_action("Utente $user", ['db', 'user-add', $user, $name], $pw . "\n") && $gen) {
                flash('ok', "Password generata per l'utente $user: $pw", 'Copiala ora: non verrà più mostrata.');
            }
            db_back($name);
        },
        'POST /db/grant' => function () {
            $name = db_param(); $user = strtolower(post('user'));
            run_action("Accesso di $user a $name", ['db', 'grant', $user, $name]);
            db_back($name);
        },
        'POST /db/revoke' => function () {
            $name = db_param(); $user = strtolower(post('user'));
            run_action("Revoca di $user da $name", ['db', 'revoke', $user, $name]);
            db_back($name);
        },
        'POST /db/user-passwd' => function () {
            $user = strtolower(post('user')); $back = strtolower(post('back'));
            if (!preg_match(RE_DB, $back)) $back = '';
            [$pw, $gen] = db_password();
            if (!db_password_ok($pw)) db_back($back);
            if (run_action("Password dell'utente $user", ['db', 'user-passwd', $user], $pw . "\n") && $gen) {
                flash('ok', "Nuova password per $user: $pw", 'Copiala ora: non verrà più mostrata.');
            }
            db_back($back);
        },
        'POST /db/host-add' => function () {
            $user = strtolower(post('user')); $net = post('net'); $back = strtolower(post('back'));
            if (!preg_match(RE_DB, $back)) $back = '';
            if (!preg_match(RE_DBUSER, $user) || !preg_match('#^(\d{1,3}\.){3}\d{1,3}(/\d{1,2})?$|^[0-9a-fA-F:]{2,39}$#', $net)) {
                flash('error', 'Utente o rete non validi (es. 203.0.113.10 o 192.168.1.0/24).'); db_back($back);
            }
            run_action("Accesso di $user da $net", ['db', 'host-add', $user, $net]);
            db_back($back);
        },
        'POST /db/host-del' => function () {
            $user = strtolower(post('user')); $net = post('net'); $back = strtolower(post('back'));
            if (!preg_match(RE_DB, $back)) $back = '';
            if (!preg_match(RE_DBUSER, $user) || !preg_match('#^(\d{1,3}\.){3}\d{1,3}(/\d{1,2})?$|^[0-9a-fA-F:]{2,39}$#', $net)) {
                flash('error', 'Utente o rete non validi.'); db_back($back);
            }
            run_action("Revoca accesso di $user da $net", ['db', 'host-del', $user, $net]);
            db_back($back);
        },
        'POST /db/user-del' => function () {
            $user = strtolower(post('user'));
            run_action("Eliminazione utente $user", ['db', 'user-del', $user]);
            db_back();
        },
    ],
];
