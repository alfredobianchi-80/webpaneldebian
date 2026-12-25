<?php
/**
 * Modulo: account FTPS (Pure-FTPd) e SFTP con chiave, tramite ftp-admin.sh
 *   - account legati a un sito (tutto il sito, httpdocs o logs in lettura e
 *     modifica o in sola lettura, httpdocs + logs in lettura)
 *   - account liberi con più percorsi, ognuno in sola lettura o in lettura e
 *     modifica, con scadenza ed eliminazione automatica
 */
declare(strict_types=1);

const RE_FTPUSER = '/^[a-z0-9][a-z0-9._-]{2,31}$/';
const RE_FTPPATH = '#^/[A-Za-z0-9._@+=, /-]{0,1000}$#';
const FTP_ACCESS = [
    'full'          => 'Tutto il sito (httpdocs, logs, tmp)',
    'httpdocs'      => 'Solo httpdocs, lettura e modifica',
    'httpdocs-ro'   => 'Solo httpdocs, sola lettura',
    'httpdocs-logs' => 'httpdocs in lettura e modifica, logs in sola lettura',
    'logs'          => 'Solo logs, lettura e modifica',
    'logs-ro'       => 'Solo logs, sola lettura',
];
const FTP_MODES = ['rw' => 'lettura e modifica', 'ro' => 'sola lettura'];

function ftp_back(string $site = ''): never {
    redirect('/ftp' . ($site !== '' ? '?site=' . urlencode($site) : ''));
}
function ftp_back_user(string $user): never {
    redirect('/ftp/account?u=' . urlencode($user));
}
function ftp_user_post(): string {
    $u = strtolower(post('username'));
    if (!preg_match(RE_FTPUSER, $u)) { flash('error', 'Nome utente non valido.'); ftp_back(); }
    return $u;
}
function ftp_password(): array {
    $p = (string)($_POST['password'] ?? '');
    if ($p !== '') return [$p, false];
    $alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    for ($i = 0; $i < 16; $i++) $p .= $alphabet[random_int(0, strlen($alphabet) - 1)];
    return [$p, true];
}
function ftp_path_ok(string $p): bool {
    return (bool)preg_match(RE_FTPPATH, $p) && !str_contains("/$p/", '/../');
}
/** Scadenza dal form: 'never' oppure AAAA-MM-GGTHH:MM; null se non valida */
function ftp_expiry_post(): ?string {
    if (post('never') === '1') return 'never';
    $e = post('expires');
    if ($e === '') return 'never';
    return preg_match('/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/', $e) ? $e : null;
}
function ftp_minutes_post(): ?string {
    $m = post('delete_after', '-1');
    return preg_match('/^(-1|0|[1-9]\d{0,6})$/', $m) ? $m : null;
}
function ftp_delete_label(string $m): string {
    return match ($m) { '-1' => 'mai', '0' => 'subito alla scadenza', default => "$m minuti dopo la scadenza" };
}
function ftp_state(string $active, string $expired): string {
    if ($expired === '1') return '<span class="badge off">scaduto</span>';
    return badge($active === '1', 'attivo', 'disattivato');
}
/** Pulsante Attiva/Disattiva (non per gli account scaduti, che si riattivano con una nuova scadenza) */
function ftp_toggle_button(string $user, string $active, string $expired, string $class = 'small'): string {
    if ($expired === '1') return '';
    return $active === '1'
        ? button_form('/ftp/toggle', ['username' => $user, 'on' => '0', 'from' => 'list'], 'Disattiva', "$class warn", "Disattivare $user? Non potrà più collegarsi, ma l'account resta e non verrà eliminato in automatico.")
        : button_form('/ftp/toggle', ['username' => $user, 'on' => '1', 'from' => 'list'], 'Attiva', $class);
}
function ftp_mode_options(string $current = 'rw'): string {
    $o = '';
    foreach (FTP_MODES as $k => $l) $o .= '<option value="' . h($k) . '"' . ($k === $current ? ' selected' : '') . '>' . h($l) . '</option>';
    return $o;
}
/** Campi comuni per scadenza ed eliminazione automatica */
function ftp_expiry_fields(string $expires = '', string $deleteAfter = '-1'): string {
    $v = $expires !== '' && $expires !== '-' ? str_replace(' ', 'T', $expires) : '';
    return '<label>Scadenza (vuota = nessuna) <input type="datetime-local" name="expires" value="' . h($v) . '"></label>
<label>Eliminazione dopo la scadenza, in minuti
<input type="number" name="delete_after" min="-1" max="9999999" step="1" value="' . h($deleteAfter) . '"></label>
<p class="muted">-1 = non eliminare mai, 0 = elimina subito alla scadenza, 1440 = un giorno dopo. I file restano sempre.</p>';
}

/** Riquadro con i dati per collegarsi ($sftp=false per chi non può impostare la chiave) */
function ftp_connection_card(bool $sftp = true): string {
    $info = server_info();
    $tls = ($info['ftp_tls'] ?? '3') === '3' ? 'login e trasferimenti cifrati' : 'login cifrato';
    return '<section class="card"><h2>Connessione</h2>
<dl><dt>FTPS</dt><dd><code>' . h($info['ftp_host'] ?? '') . '</code>, porta 21, FTP esplicito su TLS (' . h($tls) . '), modalità passiva</dd>
' . (!$sftp ? '' : '<dt>SFTP</dt><dd>' . (($info['ftp_sftp'] ?? 'no') === 'yes'
                    ? 'porta ' . h($info['ssh_port'] ?? '22') . ', solo con la chiave pubblica dell\'account'
                    : '<span class="muted">non attivo (FTP_SFTP="yes" e rilancia 04-ftp-server.sh)</span>') . '</dd>') . '</dl>
<p class="muted">In FileZilla: Crittografia «Richiedi FTP esplicito su TLS».</p>
</section>';
}

return [
    'id' => 'ftp', 'title' => 'FTP', 'path' => '/ftp', 'order' => 25,
    'enabled' => fn() => (server_info()['ftp'] ?? 'no') === 'yes',
    'access' => [
        'GET /ftp' => 'ftp.view', 'GET /ftp/account' => 'ftp.view', 'POST /ftp/add' => 'ftp.manage', 'POST /ftp/free-add' => 'ftp.manage',
        'POST /ftp/access' => 'ftp.manage', 'POST /ftp/path-add' => 'ftp.manage', 'POST /ftp/path-mode' => 'ftp.manage',
        'POST /ftp/path-del' => 'ftp.manage', 'POST /ftp/expire' => 'ftp.manage', 'POST /ftp/key' => 'ftp.manage',
        'POST /ftp/key-del' => 'ftp.manage', 'POST /ftp/passwd' => 'ftp.manage', 'POST /ftp/toggle' => 'ftp.manage',
        'POST /ftp/delete' => 'ftp.manage',
    ],
    'routes' => [
        'GET /ftp' => function () {
            $filter = strtolower(get('site'));
            if ($filter !== '' && !preg_match(RE_DOMAIN, $filter)) $filter = '';
            $rows = ''; $fsites = []; $creators = [];
            foreach (helper_rows($filter !== '' ? ['ftp-user-list', $filter] : ['ftp-user-list']) as $r) {
                if (count($r) < 11) continue;
                [$user, $kind, $site, $access, $active, $expired, $expires, $npaths, $key, $da, $created] = $r;
                $by = $r[11] ?? '-'; $temp = ($r[12] ?? '0') === '1';
                if ($by !== '-') $creators[] = $by;
                if ($kind === 'site') $fsites[] = $site;
                $attrs = filter_row([
                    'utente' => $user,
                    'tipo' => $kind === 'site' ? 'site' : ($temp ? 'temp' : 'free'),
                    'creatore' => $by === '-' ? '' : $by,
                    'sito' => $kind === 'site' ? $site : '',
                    'accesso' => $kind === 'site' ? $access : 'free',
                    'scadenza' => $expires === '-' ? 'no' : 'yes',
                    'sftp' => $key === 'yes' ? 'yes' : 'no',
                    'stato' => $expired === '1' ? 'expired' : ($active === '1' ? 'on' : 'off'),
                ]);
                $link = '/ftp/account?u=' . urlencode($user);
                $what = $kind === 'site'
                    ? '<a href="/sites/view?fqdn=' . h(urlencode($site)) . '">' . h($site) . '</a><br><small>' . h(FTP_ACCESS[$access] ?? $access) . '</small>'
                    : h($npaths) . ' percors' . ($npaths === '1' ? 'o' : 'i');
                $rows .= '<tr' . $attrs . '><td><a href="' . h($link) . '"><b>' . h($user) . '</b></a><br><small>creato ' . h($created) . ($by !== '-' ? ' da <b>' . h($by) . '</b>' : '') . '</small></td>'
                    . '<td>' . ($kind === 'site' ? 'Sito' : ($temp ? 'Temporaneo' : 'Libero')) . '</td><td>' . $what . '</td>'
                    . '<td>' . ($expires === '-' ? '<span class="muted">nessuna</span>'
                        : h($expires) . '<br><small>eliminazione: ' . h(ftp_delete_label($da)) . '</small>') . '</td>'
                    . '<td>' . ($key === 'yes' ? 'chiave' : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . ftp_state($active, $expired) . '</td>'
                    . '<td class="actions">' . ftp_toggle_button($user, $active, $expired) . '<a class="btn small" href="' . h($link) . '">' . (can('ftp.manage') ? 'Gestisci' : 'Dettagli') . '</a></td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="7" class="muted">Nessun account FTP' . ($filter ? ' per ' . h($filter) : '') . '.</td></tr>';
            $opts = '';
            foreach (sites_all() as $fqdn => $s) {
                $opts .= '<option value="' . h($fqdn) . '"' . ($fqdn === $filter ? ' selected' : '') . '>' . h($fqdn) . '</option>';
            }
            $acc = '';
            foreach (FTP_ACCESS as $k => $l) $acc .= '<option value="' . h($k) . '">' . h($l) . '</option>';
            $info = server_info();
            $dataRoot = $info['ftp_data_root'] ?? '/srv/ftp';
            $pathRows = '';
            for ($i = 0; $i < 3; $i++) {
                $pathRows .= '<div class="row"><input name="path[]" placeholder="' . ($i === 0 ? h($dataRoot) . '/cliente' : 'altro percorso (facoltativo)') . '"'
                    . ($i === 0 ? ' required' : '') . '><select name="mode[]">' . ftp_mode_options() . '</select></div>';
            }
            $title = 'FTP' . ($filter ? ' · ' . $filter : '');
            page($title, ($filter ? '<p><a href="/ftp">← tutti gli account</a></p>' : '') . '
<div class="grid2 wide-left">
<section class="card"><h2>Account</h2>' . (str_contains($rows, ' data-row') ? filter_bar('ftp-table', [
                ['key' => 'utente', 'label' => 'Utente', 'type' => 'text'],
                ['key' => 'tipo', 'label' => 'Tipo', 'type' => 'multi', 'options' => ['site' => 'Sito', 'free' => 'Libero', 'temp' => 'Temporaneo']],
                ['key' => 'creatore', 'label' => 'Creato da', 'type' => 'multi', 'options' => filter_options($creators)],
                ['key' => 'sito', 'label' => 'Sito', 'type' => 'multi', 'options' => filter_options($fsites)],
                ['key' => 'accesso', 'label' => 'Accesso', 'type' => 'multi', 'options' => FTP_ACCESS + ['free' => 'percorsi (account libero)']],
                ['key' => 'scadenza', 'label' => 'Scadenza', 'type' => 'multi', 'options' => ['yes' => 'con scadenza', 'no' => 'senza scadenza']],
                ['key' => 'sftp', 'label' => 'SFTP', 'type' => 'multi', 'options' => ['yes' => 'con chiave', 'no' => 'senza chiave']],
                ['key' => 'stato', 'label' => 'Stato', 'type' => 'multi', 'options' => ['on' => 'attivo', 'off' => 'disattivato', 'expired' => 'scaduto']],
            ]) : '') . '
<table id="ftp-table"><tr><th>Utente</th><th>Tipo</th><th>Accesso a</th><th>Scadenza</th><th>SFTP</th><th>Stato</th><th></th></tr>' . $rows . '</table></section>
<div>' . only('/ftp/add', '
<section class="card"><h2>Nuovo account per un sito</h2>'
                . ($opts === '' ? '<p class="muted">Nessun sito: crea prima un sito oppure usa un account libero.</p>' : '
<form method="post" action="/ftp/add" data-busy>' . csrf_field() . '
<label>Nome utente <input name="username" pattern="[a-z0-9][a-z0-9._-]{2,31}" required placeholder="es. mario.rossi"></label>
<label>Sito <select name="site">' . $opts . '</select></label>
<label>Accesso <select name="access">' . $acc . '</select></label>
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<button class="btn primary">Crea account</button></form>') . '
</section>
<section class="card"><h2>Nuovo account libero</h2>
<p class="muted">Non legato a un sito: vede solo i percorsi indicati, ognuno con il suo tipo di accesso.
Ammessi solo percorsi dentro <code>' . h($info['ftp_free_roots'] ?? '') . '</code>.</p>
<form method="post" action="/ftp/free-add" data-busy>' . csrf_field() . '
<label>Nome utente <input name="username" pattern="[a-z0-9][a-z0-9._-]{2,31}" required placeholder="es. cliente.rossi"></label>
<label>Percorsi e accesso</label>' . $pathRows . '
<label class="check"><input type="checkbox" name="create" value="1" checked> Crea le cartelle che mancano (solo dentro ' . h($dataRoot) . ')</label>
' . ftp_expiry_fields() . '
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<button class="btn primary">Crea account libero</button></form>
</section>') . '
' . ftp_connection_card() . '</div></div>');
        },

        'GET /ftp/account' => function () {
            $user = strtolower(get('u'));
            if (!preg_match(RE_FTPUSER, $user)) ftp_back();
            $acc = null; $fp = ''; $paths = [];
            foreach (helper_rows(['ftp', 'user-show', $user]) as $r) {
                if ($r[0] === 'account' && count($r) >= 10) $acc = $r;
                elseif ($r[0] === 'key') $fp = $r[1] ?? '';
                elseif ($r[0] === 'path' && count($r) >= 4) $paths[] = $r;
            }
            if ($acc === null) { flash('error', "Account $user non trovato."); ftp_back(); }
            [, $u, $kind, $site, $access, $active, $expired, $expires, $da, $created] = $acc;
            $by = $acc[10] ?? '-'; $temp = ($acc[11] ?? '0') === '1';
            $info = server_info();
            $dataRoot = $info['ftp_data_root'] ?? '/srv/ftp';
            $f = ['username' => $u];
            $hidden = csrf_field() . '<input type="hidden" name="username" value="' . h($u) . '">';

            $state = '<dl><dt>Tipo</dt><dd>' . ($kind === 'site'
                    ? 'legato al sito <a href="/sites/view?fqdn=' . h(urlencode($site)) . '">' . h($site) . '</a> · <a href="/files/view?e=' . h(rawurlencode('site:' . $site)) . '">File</a>' : ($temp ? 'account temporaneo' : 'account libero')) . '</dd>'
                . '<dt>Stato</dt><dd>' . ftp_state($active, $expired) . '</dd>'
                . '<dt>Scadenza</dt><dd>' . ($expires === '-' ? 'nessuna' : h($expires)) . '</dd>'
                . ($temp ? '<dt>Proroga</dt><dd>' . (($acc[12] ?? '0') === '1' ? 'scadenza già prorogata da chi ha creato l\'account' : 'scadenza non prorogata') . '</dd>' : '')
                . '<dt>Eliminazione</dt><dd>' . h(ftp_delete_label($da)) . '</dd>'
                . '<dt>Creato</dt><dd>' . h($created) . ($by !== '-' && $by !== '' ? ' da <b>' . h($by) . '</b>' : '') . '</dd></dl><div class="buttons">'
                . ($expired === '1' ? '<span class="muted">Per riattivarlo imposta una nuova scadenza.</span> '
                    : ($active === '1' ? button_form('/ftp/toggle', $f + ['on' => '0'], 'Disattiva', 'warn', "Disattivare $u? Non potrà più collegarsi, ma l'account resta e non verrà eliminato in automatico.")
                                       : '<span class="muted">Disattivato a mano: non scade e non viene eliminato in automatico.</span> '
                                         . button_form('/ftp/toggle', $f + ['on' => '1'], 'Attiva', '')))
                . button_form('/ftp/delete', $f, 'Elimina account', 'danger', "Eliminare l'account FTP $u? I file restano.") . '</div>';

            if ($kind === 'site') {
                $opts = '';
                foreach (FTP_ACCESS as $k => $l) $opts .= '<option value="' . h($k) . '"' . ($k === $access ? ' selected' : '') . '>' . h($l) . '</option>';
                $perm = '<section class="card"><h2>Permessi di accesso</h2>' . (!can_do('/ftp/access') ? '<p>' . h(FTP_ACCESS[$access] ?? $access) . '</p></section>' : '
<form method="post" action="/ftp/access" data-busy>' . $hidden . '
<label>Cartelle del sito <select name="access">' . $opts . '</select></label>
<button class="btn primary">Salva</button></form>
<p class="muted">Le sessioni aperte vengono chiuse: al prossimo accesso l\'utente vede le nuove cartelle.</p></section>');
            } else {
                $prow = '';
                foreach ($paths as [, $name, $path, $mode]) {
                    $files = function_exists('fm_ftp_url_for') ? fm_ftp_url_for($path) : '';
                    $prow .= '<tr><td><code>/' . h($name) . '</code></td><td><code>' . h($path) . '</code></td><td>'
                        . (!can_do('/ftp/path-mode') ? h(FTP_MODES[$mode] ?? $mode) : '<form method="post" action="/ftp/path-mode" class="path-mode" data-busy>' . $hidden
                        . '<input type="hidden" name="path" value="' . h($path) . '">'
                        . '<select name="mode">' . ftp_mode_options($mode) . '</select> <button class="btn small">Applica</button></form>') . '</td>'
                        . '<td class="actions">' . ($files !== '' ? '<a class="btn small" href="' . h($files) . '">File</a>' : '') . button_form('/ftp/path-del', $f + ['path' => $path], 'Rimuovi', 'small danger', "Togliere $path a $u? I file restano.") . '</td></tr>';
                }
                if ($prow === '') $prow = '<tr><td colspan="4" class="muted">Nessun percorso: l\'account non vede nulla.</td></tr>';
                $perm = '<section class="card"><h2>Percorsi e permessi</h2>
<table><tr><th>Cartella vista</th><th>Percorso sul server</th><th>Accesso</th><th></th></tr>' . $prow . '</table>' . only('/ftp/path-add', '
<h3>Aggiungi percorso</h3>
<form method="post" action="/ftp/path-add" data-busy>' . $hidden . '
<div class="row"><input name="path" required placeholder="' . h($dataRoot . '/cartella') . '"><select name="mode">' . ftp_mode_options() . '</select></div>
<label class="check"><input type="checkbox" name="create" value="1"> Crea la cartella se manca (solo dentro ' . h($dataRoot) . ')</label>
<button class="btn primary">Aggiungi</button></form>
<p class="muted">Ammessi solo percorsi dentro <code>' . h($info['ftp_free_roots'] ?? '') . '</code>, che non si sovrappongono tra loro.</p>') . '</section>';
            }

            $expForm = only('/ftp/expire', '<section class="card"><h2>Scadenza</h2>
<form method="post" action="/ftp/expire" data-busy>' . $hidden . ftp_expiry_fields($expires, $da) . '
<label class="check"><input type="checkbox" name="never" value="1"> Nessuna scadenza</label>
<button class="btn primary">' . ($expired === '1' ? 'Riattiva con questa scadenza' : 'Salva scadenza') . '</button></form></section>');

            $sftpOn = ($info['ftp_sftp'] ?? 'no') === 'yes';
            $keyForm = '<section class="card"><h2>Chiave SFTP</h2>'
                . (!$sftpOn ? '<p class="muted">SFTP non è attivo sul server: la chiave verrà usata quando lo attivi (FTP_SFTP="yes" e rilancia 04-ftp-server.sh).</p>' : '')
                . ($fp !== ''
                    ? '<p>Chiave attuale:<br><code>' . h($fp) . '</code></p><div class="buttons">'
                      . button_form('/ftp/key-del', $f, 'Rimuovi chiave', 'small danger', "Rimuovere la chiave SFTP di $u?") . '</div>'
                    : '<p class="muted">Nessuna chiave: l\'account entra solo via FTPS con la password.</p>')
                . only('/ftp/key', '<form method="post" action="/ftp/key" data-busy>' . $hidden . '
<label>Chiave pubblica (una riga, es. <code>ssh-ed25519 AAAA… nome</code>) <textarea name="key" rows="3" required></textarea></label>
<button class="btn primary">' . ($fp !== '' ? 'Sostituisci chiave' : 'Imposta chiave') . '</button></form>')
                . ($sftpOn ? '<p class="muted">Connessione: <code>sftp -P ' . h($info['ssh_port'] ?? '22') . ' ' . h($u) . '@' . h($info['ftp_host'] ?? '') . '</code></p>' : '')
                . '</section>';

            $pwForm = only('/ftp/passwd', '<section class="card"><h2>Password FTPS</h2>
<form method="post" action="/ftp/passwd" data-busy>' . $hidden . '
<label>Nuova password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<button class="btn primary">Imposta</button></form></section>');

            page("FTP · $u", '<p><a href="/ftp">← tutti gli account</a></p>
<div class="grid2 wide-left">
<div><section class="card"><h2>Account ' . h($u) . '</h2>' . $state . '</section>' . $perm . '</div>
<div>' . $expForm . $keyForm . $pwForm . '</div></div>');
        },

        'POST /ftp/add' => function () {
            $user = ftp_user_post(); $site = strtolower(post('site')); $access = post('access', 'full');
            if (!preg_match(RE_DOMAIN, $site) || !isset(FTP_ACCESS[$access])) { flash('error', 'Sito o accesso non validi.'); ftp_back(); }
            [$pw, $gen] = ftp_password();
            if (strlen($pw) < 10) { flash('error', 'La password deve avere almeno 10 caratteri.'); ftp_back($site); }
            if (run_action("Account FTP $user", ['ftp', 'user-add', $user, $site, $access, '--by', current_user()], $pw . "\n")) {
                if ($gen) flash('ok', "Password generata per $user: $pw", 'Copiala ora: non verrà più mostrata.');
                ftp_back_user($user);
            }
            if (post('back') === 'site') redirect('/sites/view?fqdn=' . urlencode($site) . '#ftp');
            ftp_back($site);
        },
        'POST /ftp/free-add' => function () {
            $user = ftp_user_post();
            $args = ['ftp', 'free-add', $user, '--by', current_user()];
            $paths = (array)($_POST['path'] ?? []); $modes = (array)($_POST['mode'] ?? []);
            foreach ($paths as $i => $p) {
                $p = rtrim(trim((string)$p), '/');
                if ($p === '') continue;
                if (!ftp_path_ok($p)) { flash('error', "Percorso non valido: $p"); ftp_back(); }
                $m = ($modes[$i] ?? 'rw') === 'ro' ? 'ro' : 'rw';
                array_push($args, "--$m", $p);
            }
            if (count($args) === 5) { flash('error', 'Indica almeno un percorso.'); ftp_back(); }
            if (post('create') === '1') $args[] = '--create';
            $exp = ftp_expiry_post(); $da = ftp_minutes_post();
            if ($exp === null || $da === null) { flash('error', 'Scadenza o minuti di eliminazione non validi.'); ftp_back(); }
            if ($exp !== 'never') array_push($args, '--expires', $exp);
            array_push($args, '--delete-after', $da);
            [$pw, $gen] = ftp_password();
            if (strlen($pw) < 10) { flash('error', 'La password deve avere almeno 10 caratteri.'); ftp_back(); }
            if (run_action("Account libero $user", $args, $pw . "\n")) {
                if ($gen) flash('ok', "Password generata per $user: $pw", 'Copiala ora: non verrà più mostrata.');
                ftp_back_user($user);
            }
            ftp_back();
        },
        'POST /ftp/access' => function () {
            $user = ftp_user_post(); $access = post('access');
            if (!isset(FTP_ACCESS[$access])) { flash('error', 'Accesso non valido.'); ftp_back_user($user); }
            run_action("Accesso di $user", ['ftp', 'user-access', $user, $access]);
            ftp_back_user($user);
        },
        'POST /ftp/path-add' => function () {
            $user = ftp_user_post(); $path = rtrim(post('path'), '/'); $mode = post('mode') === 'ro' ? 'ro' : 'rw';
            if (!ftp_path_ok($path)) { flash('error', 'Percorso non valido.'); ftp_back_user($user); }
            $args = ['ftp', 'path-add', $user, $path, $mode];
            if (post('create') === '1') $args[] = '--create';
            run_action("Percorso $path per $user", $args);
            ftp_back_user($user);
        },
        'POST /ftp/path-mode' => function () {
            $user = ftp_user_post(); $path = post('path'); $mode = post('mode') === 'ro' ? 'ro' : 'rw';
            if (!ftp_path_ok($path)) { flash('error', 'Percorso non valido.'); ftp_back_user($user); }
            run_action("Accesso a $path per $user", ['ftp', 'path-mode', $user, $path, $mode]);
            ftp_back_user($user);
        },
        'POST /ftp/path-del' => function () {
            $user = ftp_user_post(); $path = post('path');
            if (!ftp_path_ok($path)) { flash('error', 'Percorso non valido.'); ftp_back_user($user); }
            run_action("Rimozione di $path per $user", ['ftp', 'path-del', $user, $path]);
            ftp_back_user($user);
        },
        'POST /ftp/expire' => function () {
            $user = ftp_user_post();
            $exp = ftp_expiry_post(); $da = ftp_minutes_post();
            if ($exp === null || $da === null) { flash('error', 'Scadenza o minuti di eliminazione non validi.'); ftp_back_user($user); }
            run_action("Scadenza di $user", ['ftp', 'user-expire', $user, $exp, $da]);
            ftp_back_user($user);
        },
        'POST /ftp/key' => function () {
            $user = ftp_user_post();
            $key = trim(preg_replace('/\s+/', ' ', (string)($_POST['key'] ?? '')));
            if ($key === '' || strlen($key) > 16384) { flash('error', 'Chiave non valida.'); ftp_back_user($user); }
            run_action("Chiave SFTP di $user", ['ftp', 'user-key', $user], $key . "\n");
            ftp_back_user($user);
        },
        'POST /ftp/key-del' => function () {
            $user = ftp_user_post();
            run_action("Rimozione chiave SFTP di $user", ['ftp', 'user-key-del', $user]);
            ftp_back_user($user);
        },
        'POST /ftp/passwd' => function () {
            $user = ftp_user_post();
            [$pw, $gen] = ftp_password();
            if (strlen($pw) < 10) { flash('error', 'La password deve avere almeno 10 caratteri.'); ftp_back_user($user); }
            if (run_action("Password FTP di $user", ['ftp', 'user-passwd', $user], $pw . "\n") && $gen) {
                flash('ok', "Nuova password per $user: $pw", 'Copiala ora: non verrà più mostrata.');
            }
            ftp_back_user($user);
        },
        'POST /ftp/toggle' => function () {
            $user = ftp_user_post(); $on = post('on') === '1';
            run_action(($on ? 'Attivazione ' : 'Disattivazione ') . "FTP $user", ['ftp', $on ? 'user-enable' : 'user-disable', $user]);
            if (post('from') === 'list') ftp_back();
            ftp_back_user($user);
        },
        'POST /ftp/delete' => function () {
            $user = ftp_user_post();
            run_action("Eliminazione account FTP $user", ['ftp', 'user-del', $user]);
            ftp_back();
        },
    ],
];
