<?php
/**
 * Modulo: account FTP temporanei, per chi ha solo l'autorizzazione ftp.temp.
 * Account liberi con scadenza obbligatoria in una sottocartella dello spazio FTP;
 * ognuno vede solo i propri. I limiti veri sono in ftp-admin.sh (free-add --temp).
 */
declare(strict_types=1);

/** Limiti e account dell'utente: [giorni, ora del server, scadenza proposta, scadenza massima] e righe */
function ftp_temp_data(): array {
    $limits = null; $rows = [];
    foreach (helper_rows(['ftp', 'temp-list', current_user()]) as $r) {
        if ($r[0] === 'limits' && count($r) >= 5) $limits = array_slice($r, 1);
        elseif ($r[0] === 'account' && count($r) >= 9) $rows[] = array_slice($r, 1);
    }
    return [$limits, $rows];
}

return [
    'id' => 'ftp-temp', 'title' => 'FTP temporanei', 'path' => '/ftp-temp', 'order' => 26,
    'enabled' => fn() => (server_info()['ftp'] ?? 'no') === 'yes',
    'menu' => fn() => !can('ftp.manage'),     // chi gestisce l'FTP usa la sezione completa
    'access' => ['GET /ftp-temp' => 'ftp.temp', 'POST /ftp-temp/add' => 'ftp.temp'],
    'routes' => [
        'GET /ftp-temp' => function () {
            [$limits, $accounts] = ftp_temp_data();
            $root = rtrim(server_info()['ftp_data_root'] ?? '/srv/ftp', '/');
            $old = $_SESSION['ftp_temp_draft'] ?? []; unset($_SESSION['ftp_temp_draft']);
            $rows = '';
            foreach ($accounts as [$user, $active, $expired, $expires, $da, $created, $path, $mode]) {
                $name = can('ftp.view') ? '<a href="/ftp/account?u=' . h(urlencode($user)) . '"><b>' . h($user) . '</b></a>' : '<b>' . h($user) . '</b>';
                $rows .= '<tr><td>' . $name . '<br><small>creato ' . h($created) . '</small></td>'
                    . '<td><code>' . h($path) . '</code><br><small>' . h(FTP_MODES[$mode] ?? '') . '</small></td>'
                    . '<td>' . h($expires) . '<br><small>eliminazione: ' . h($da === '1440' ? 'un giorno dopo' : ftp_delete_label($da)) . '</small></td>'
                    . '<td>' . ftp_state($active, $expired) . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="4" class="muted">Non hai account FTP temporanei.</td></tr>';
            if ($limits === null) {
                $form = '<p class="flash error">Il server non risponde: riprova più tardi o avvisa un amministratore.</p>';
            } else {
                [$days, $now, $default, $max] = $limits;
                $t = fn(string $v) => h(str_replace(' ', 'T', $v));
                $form = '<form method="post" action="/ftp-temp/add" data-busy>' . csrf_field() . '
<label>Nome utente <input name="username" pattern="[a-z0-9][a-z0-9._\-]{2,31}" required placeholder="es. cliente.rossi" value="' . h($old['username'] ?? '') . '"></label>
<label>Cartella dentro <code>' . h($root) . '/</code> (vuota = come il nome utente)
<input name="folder" pattern="[A-Za-z0-9._@+=, \/\-]{1,200}" placeholder="es. rossi/consegna" value="' . h($old['folder'] ?? '') . '"></label>
<label>Accesso <select name="mode">' . ftp_mode_options(($old['mode'] ?? 'rw') === 'ro' ? 'ro' : 'rw') . '</select></label>
<label>Scadenza <input type="datetime-local" name="expires" required min="' . $t($now) . '" max="' . $t($max) . '" value="' . ($old['expires'] ?? '' ?: $t($default)) . '"></label>
<p class="muted">Ora del server: ' . h(date('d/m/Y H:i', (int)strtotime($now))) . '. Al massimo ' . h($days) . ($days === '1' ? ' giorno' : ' giorni') . ' da adesso.</p>
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<button class="btn primary">Crea account</button></form>
<p class="muted">La cartella viene creata se manca. Alla scadenza l\'account non entra più e un giorno dopo viene eliminato: i file restano.
Per modificarlo o eliminarlo prima chiedi a un amministratore.</p>';
            }
            page('FTP temporanei', '
<div class="grid2 wide-left">
<section class="card"><h2>I tuoi account</h2>
<table><tr><th>Utente</th><th>Cartella</th><th>Scadenza</th><th>Stato</th></tr>' . $rows . '</table></section>
<div><section class="card"><h2>Nuovo account temporaneo</h2>' . $form . '</section>' . ftp_connection_card(false) . '</div></div>');
        },

        'POST /ftp-temp/add' => function () {
            $fail = function (string $msg): never {
                if ($msg !== '') flash('error', $msg);
                $_SESSION['ftp_temp_draft'] = ['username' => post('username'), 'folder' => post('folder'), 'mode' => post('mode'),
                    'expires' => preg_match('/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/', post('expires')) ? post('expires') : ''];
                redirect('/ftp-temp');
            };
            $user = strtolower(post('username'));
            if (!preg_match(RE_FTPUSER, $user)) $fail('Nome utente non valido: da 3 a 32 caratteri tra lettere minuscole, numeri, punto, trattino e _.');
            $root = rtrim(server_info()['ftp_data_root'] ?? '/srv/ftp', '/');
            $folder = trim(post('folder'), '/ ');
            $path = $root . '/' . ($folder === '' ? $user : $folder);
            if (!ftp_path_ok($path)) $fail('Cartella non valida.');
            $exp = ftp_expiry_post();
            if ($exp === null || $exp === 'never') $fail('Indica la scadenza.');
            [$pw, $gen] = ftp_password();
            if (strlen($pw) < 10) $fail('La password deve avere almeno 10 caratteri.');
            $mode = post('mode') === 'ro' ? '--ro' : '--rw';
            if (!run_action("Account FTP temporaneo $user", ['ftp', 'free-add', $user, '--temp', '--by', current_user(),
                $mode, $path, '--create', '--expires', $exp], $pw . "\n")) $fail('');
            if ($gen) flash('ok', "Password generata per $user: $pw", 'Copiala ora: non verrà più mostrata.');
            redirect('/ftp-temp');
        },
    ],
];
