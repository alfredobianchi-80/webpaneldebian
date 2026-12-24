<?php
/**
 * Modulo: account FTP temporanei, per chi ha solo l'autorizzazione ftp.temp.
 * Account liberi con scadenza obbligatoria, ognuno nella cartella temporanei/<utente> dello spazio FTP.
 * Ognuno vede e gestisce solo i propri: i limiti veri sono in ftp-admin.sh (free-add --temp, temp-*).
 */
declare(strict_types=1);

/** Limiti e account dell'utente: [giorni, ora del server, scadenza massima] e righe */
function ftp_temp_data(): array {
    $limits = null; $rows = [];
    foreach (helper_rows(['ftp', 'temp-list', current_user()]) as $r) {
        if ($r[0] === 'limits' && count($r) >= 4) $limits = array_slice($r, 1);
        elseif ($r[0] === 'account' && count($r) >= 12) $rows[] = array_slice($r, 1);
    }
    return [$limits, $rows];
}

/** Nome dell'account dal modulo; che sia dell'utente collegato lo controlla ftp-admin.sh */
function ftp_temp_user_post(): string {
    $u = strtolower(post('username'));
    if (!preg_match(RE_FTPUSER, $u)) { flash('error', 'Nome utente non valido.'); redirect('/ftp-temp'); }
    return $u;
}

return [
    'id' => 'ftp-temp', 'title' => 'FTP temporanei', 'path' => '/ftp-temp', 'order' => 26,
    'enabled' => fn() => (server_info()['ftp'] ?? 'no') === 'yes',
    'menu' => fn() => !can('ftp.manage'),     // chi gestisce l'FTP usa la sezione completa
    'access' => ['GET /ftp-temp' => 'ftp.temp', 'POST /ftp-temp/add' => 'ftp.temp',
        'POST /ftp-temp/extend' => 'ftp.temp', 'POST /ftp-temp/passwd' => 'ftp.temp', 'POST /ftp-temp/delete' => 'ftp.temp'],
    'routes' => [
        'GET /ftp-temp' => function () {
            [$limits, $accounts] = ftp_temp_data();
            $root = rtrim(server_info()['ftp_data_root'] ?? '/srv/ftp', '/');
            $old = $_SESSION['ftp_temp_draft'] ?? []; unset($_SESSION['ftp_temp_draft']);
            $days = $limits[0] ?? '7';
            $dayLabel = $days . ($days === '1' ? ' giorno' : ' giorni');
            $rows = '';
            foreach ($accounts as [$user, $active, $expired, $expires, $da, $created, $path, $mode, $extended, $canExtend, $extendFrom]) {
                $name = can('ftp.view') ? '<a href="/ftp/account?u=' . h(urlencode($user)) . '"><b>' . h($user) . '</b></a>' : '<b>' . h($user) . '</b>';
                $rows .= '<tr><td>' . $name . '<br><small>creato ' . h($created) . '</small></td>'
                    . '<td><code>' . h($path) . '</code><br><small>' . h(FTP_MODES[$mode] ?? '') . '</small></td>'
                    . '<td>' . h($expires) . '<br><small>eliminazione: ' . h((int)$da > 0 && (int)$da % 1440 === 0 ? ($da === '1440' ? 'un giorno' : (int)$da / 1440 . ' giorni') . ' dopo' : ftp_delete_label($da))
                    . ($extended === '1' ? '<br>già prorogata' : '')
                    . ($canExtend === 'late' ? '<br>scaduto da più di 3 giorni: può riattivarlo solo un amministratore'
                        : ($extended === '1' || $canExtend === 'yes' || $extendFrom === '-' ? '' : '<br>prorogabile dal ' . h($extendFrom))) . '</small></td>'
                    . '<td>' . ftp_state($active, $expired) . '</td><td class="actions">'
                    . ($canExtend !== 'yes' ? '' : button_form('/ftp-temp/extend', ['username' => $user], 'Proroga di ' . $dayLabel, 'small',
                        "Prorogare la scadenza di $user di $dayLabel? Si può fare una volta sola."))
                    . '<details class="inline-details"><summary class="btn small">Password</summary><form method="post" action="/ftp-temp/passwd" data-busy>' . csrf_field()
                    . '<input type="hidden" name="username" value="' . h($user) . '"><input type="password" name="password" minlength="10" placeholder="vuota = generata" autocomplete="new-password">'
                    . '<button class="btn small primary">Imposta</button></form></details>'
                    . button_form('/ftp-temp/delete', ['username' => $user], 'Elimina', 'small danger', "Eliminare l'account FTP $user? I file restano sul server.") . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="5" class="muted">Non hai account FTP temporanei.</td></tr>';
            if ($limits === null) {
                $form = '<p class="flash error">Il server non risponde: riprova più tardi o avvisa un amministratore.</p>';
            } else {
                [, $now, $max] = $limits;
                $t = fn(string $v) => h(str_replace(' ', 'T', $v));
                $form = '<form method="post" action="/ftp-temp/add" data-busy>' . csrf_field() . '
<label>Nome utente <input name="username" pattern="[a-z0-9][a-z0-9._\-]{2,31}" required placeholder="es. cliente.rossi" value="' . h($old['username'] ?? '') . '"></label>
<label>Cartella <input id="temp-dir" data-base="' . h($root) . '/temporanei/" value="' . h($root . '/temporanei/' . (($old['username'] ?? '') ?: 'nomeutente')) . '" readonly></label>
<label>Accesso <select name="mode">' . ftp_mode_options(($old['mode'] ?? 'rw') === 'ro' ? 'ro' : 'rw') . '</select></label>
<label>Scadenza <input type="datetime-local" name="expires" required min="' . $t($now) . '" max="' . $t($max) . '" value="' . ($old['expires'] ?? '' ?: $t($max)) . '"></label>
<p class="muted">Ora del server: ' . h(date('d/m/Y H:i', (int)strtotime($now))) . '. Al massimo ' . h($dayLabel) . ' da adesso.</p>
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<button class="btn primary">Crea account</button></form>
<p class="muted">La cartella viene creata se manca. Alla scadenza l\'account non entra più e 5 giorni dopo viene eliminato: i file restano.
La scadenza si può prorogare di ' . h($dayLabel) . ' una volta sola, da 2 giorni prima a 3 giorni dopo la scadenza;
più tardi può riattivare l\'account solo un amministratore.</p>
<script nonce="' . csp_nonce() . '">
(function () {
  var d = document.getElementById("temp-dir"), u = d.form.elements.username;
  u.addEventListener("input", function () { d.value = d.getAttribute("data-base") + (u.value.trim().toLowerCase() || "nomeutente"); });
})();
</script>';
            }
            page('FTP temporanei', '
<section class="card"><h2>I tuoi account</h2>
<table><tr><th>Utente</th><th>Cartella</th><th>Scadenza</th><th>Stato</th><th></th></tr>' . $rows . '</table></section>
<div class="grid2 wide-left"><section class="card"><h2>Nuovo account temporaneo</h2>' . $form . '</section>' . ftp_connection_card(false) . '</div>');
        },

        'POST /ftp-temp/add' => function () {
            $fail = function (string $msg): never {
                if ($msg !== '') flash('error', $msg);
                $_SESSION['ftp_temp_draft'] = ['username' => post('username'), 'mode' => post('mode'),
                    'expires' => preg_match('/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/', post('expires')) ? post('expires') : ''];
                redirect('/ftp-temp');
            };
            $user = strtolower(post('username'));
            if (!preg_match(RE_FTPUSER, $user)) $fail('Nome utente non valido: da 3 a 32 caratteri tra lettere minuscole, numeri, punto, trattino e _.');
            $root = rtrim(server_info()['ftp_data_root'] ?? '/srv/ftp', '/');
            $path = $root . '/temporanei/' . $user;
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
        'POST /ftp-temp/extend' => function () {
            $user = ftp_temp_user_post();
            run_action("Proroga di $user", ['ftp', 'temp-extend', $user, '--by', current_user()]);
            redirect('/ftp-temp');
        },
        'POST /ftp-temp/passwd' => function () {
            $user = ftp_temp_user_post();
            [$pw, $gen] = ftp_password();
            if (strlen($pw) < 10) { flash('error', 'La password deve avere almeno 10 caratteri.'); redirect('/ftp-temp'); }
            if (run_action("Password FTP di $user", ['ftp', 'temp-passwd', $user, '--by', current_user()], $pw . "\n") && $gen) {
                flash('ok', "Nuova password per $user: $pw", 'Copiala ora: non verrà più mostrata.');
            }
            redirect('/ftp-temp');
        },
        'POST /ftp-temp/delete' => function () {
            $user = ftp_temp_user_post();
            run_action("Eliminazione account FTP $user", ['ftp', 'temp-del', $user, '--by', current_user()]);
            redirect('/ftp-temp');
        },
    ],
];
