<?php
/** Modulo: login, autenticazione a due fattori, logout e utenti del pannello */
declare(strict_types=1);

/** Utente per cui è in corso un'associazione: chi sta entrando, oppure quello scelto da una scheda */
function enroll_target(): ?array {
    $e = $_SESSION['enroll'] ?? null;
    if (!$e || time() - $e['ts'] > MFA_ENROLL_TIME) { unset($_SESSION['enroll']); return null; }
    return db_row('SELECT * FROM users WHERE id=?', [$e['uid']]);
}

function enroll_start(int $uid): void {
    $_SESSION['enroll'] = ['uid' => $uid, 'secret' => bin2hex(random_bytes(20)), 'ts' => time()];
}

/** QR, chiave da scrivere a mano e campo per il primo codice */
function enroll_form(array $u, string $action): string {
    $secret = hex2bin($_SESSION['enroll']['secret']);
    if (mfa_key() === null) {
        return '<div class="flash error"><strong>Associazione non possibile: manca la chiave di cifratura. Sul server lancia '
            . 'panel/install-panel.sh, che la crea.</strong></div>';
    }
    $qr = mfa_qr_png(mfa_uri($secret, $u['username'])) !== null
        ? '<img class="qr" src="/mfa/qr?v=' . bin2hex(random_bytes(4)) . '" alt="Codice QR da inquadrare con l\'app">'
        : '<p class="muted">Codice QR non disponibile (il programma qrencode manca o non funziona): scrivi la chiave a mano.</p>';
    return '<ol class="steps">
<li>Apri l\'app di autenticazione sul telefono (Google Authenticator, Microsoft Authenticator o simili) e aggiungi un account.
<small>In Microsoft Authenticator scegli «Altro account».</small></li>
<li>Inquadra il codice:' . $qr . '
<details><summary>Non riesci a inquadrarlo?</summary><p>Scrivi questa chiave nell\'app, come account basato sull\'ora (TOTP):</p>
<p><code class="secret">' . h(implode(' ', str_split(base32_encode($secret), 4))) . '</code></p></details></li>
<li>Scrivi il codice di 6 cifre mostrato dall\'app:
<form method="post" action="' . h($action) . '">' . csrf_field() . '
<label>Codice <input name="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9 ]{6,7}" maxlength="7" required autofocus></label>
<button class="btn primary">Associa</button></form></li></ol>
<p class="muted">Ora del server: ' . h(date('d/m/Y H:i:s T')) . '. Se non corrisponde a quella del telefono, i codici vengono rifiutati.</p>';
}

/** Controlla il primo codice e salva. Ritorna i codici di recupero, o null dopo aver mostrato l'errore. */
function enroll_finish(array $u, bool $onlyNew): ?array {
    if (mfa_key() === null) { flash('error', 'Associazione non possibile: manca la chiave di cifratura.'); return null; }
    $secret = hex2bin($_SESSION['enroll']['secret']);
    $step = totp_step($secret, preg_replace('/\s+/', '', post('code')));
    if ($step === null) { flash('error', mfa_error('bad')); return null; }
    $codes = mfa_enroll((int)$u['id'], $secret, $step, $onlyNew);
    if ($codes === null) flash('error', 'A questo utente è già stata associata un\'app: accedi di nuovo.');
    return $codes;
}

/** Password (e codice, se ha l'app) di chi sta operando */
function confirm_fields(): string {
    $me = current_row();
    return '<div class="row"><label>La tua password <input type="password" name="confirm_password" autocomplete="current-password" required></label>'
        . (mfa_on() && $me['mfa_secret'] !== null
            ? '<label>Il tuo codice <input name="confirm_code" autocomplete="one-time-code" maxlength="12" required></label>' : '') . '</div>';
}

/** Verifica confirm_fields(); se non va, avvisa e torna a $back */
function confirm_check(string $back): void {
    $me = current_row();
    if (login_blocked()) {
        $err = 'Troppi tentativi falliti: riprova tra 15 minuti.';
    } elseif (!password_verify((string)($_POST['confirm_password'] ?? ''), $me['password'])) {
        login_fail();
        $err = 'La tua password non è corretta.';
    } elseif (mfa_on() && $me['mfa_secret'] !== null && !in_array($res = mfa_check($me, post('confirm_code')), ['ok', 'recovery'], true)) {
        $err = mfa_error($res);
    } else {
        return;
    }
    audit('panel-confirm', $back, false);
    flash('error', $err);
    redirect($back);
}

/** Utente indicato dal modulo o dall'indirizzo; se non esiste torna all'elenco */
function card_user(string $name): array {
    $u = db_row('SELECT * FROM users WHERE username=?', [$name]);
    if (!$u) { flash('error', 'Utente non trovato.'); redirect('/users'); }
    return $u;
}
function card_url(array $u): string { return '/users/view?u=' . rawurlencode($u['username']); }

function show_recovery(array $u, array $codes): never {
    $_SESSION['recovery_show'] = ['user' => $u['username'], 'codes' => $codes];
    redirect('/users/recovery');
}

const MFA_OFF_NOTE = '<div class="flash warn"><strong>L\'autenticazione a due fattori è spenta per tutti (PANEL_MFA in server.conf).</strong></div>';

return [
    'id' => 'users', 'title' => 'Utenti pannello', 'path' => '/users', 'order' => 90,
    'routes' => [
        'GET /login' => function () {
            if (current_user()) redirect('/');
            $blocked = login_blocked()
                ? '<div class="flash error"><strong>Troppi tentativi falliti: riprova tra 15 minuti.</strong></div>' : '';
            page('Accesso', $blocked . '<form method="post" action="/login" class="card narrow">' . csrf_field() . '
                <label>Utente <input name="username" autocomplete="username" required autofocus></label>
                <label>Password <input type="password" name="password" autocomplete="current-password" required></label>
                <button class="btn primary">Entra</button></form>');
        },
        'POST /login' => function () {
            $res = try_login(post('username'), (string)($_POST['password'] ?? ''));
            if ($res === 'code') redirect('/login/code');
            if ($res === 'enroll') redirect('/login/setup');
            if ($res === 'ok') redirect('/');
            flash('error', login_blocked() ? 'Troppi tentativi falliti: riprova tra 15 minuti.' : 'Utente o password errati.');
            redirect('/login');
        },
        // ------------------------------------------- secondo passaggio --
        'GET /login/code' => function () {
            $u = pending_user();
            if (!$u || $u['mfa_secret'] === null) redirect('/login');
            page('Codice di accesso', '<div class="card narrow"><form method="post" action="/login/code">' . csrf_field() . '
<label>Codice dell\'app per ' . h($u['username']) . ' <input name="code" autocomplete="one-time-code" maxlength="12" required autofocus></label>
<p class="muted">Apri l\'app di autenticazione e scrivi il codice di 6 cifre. Se non hai il telefono, scrivi un codice di recupero.</p>
<button class="btn primary">Entra</button></form>
<form method="post" action="/login/cancel" class="buttons">' . csrf_field() . '<button class="btn small">Annulla</button></form></div>');
        },
        'POST /login/code' => function () {
            $u = pending_user();
            if (!$u || $u['mfa_secret'] === null) redirect('/login');
            $res = mfa_check($u, post('code'));
            if ($res !== 'ok' && $res !== 'recovery') {
                audit('login-mfa', $u['username'], false);
                flash('error', mfa_error($res));
                redirect('/login/code');
            }
            complete_login($u, $res === 'recovery' ? 'recovery' : 'code');
            if ($res === 'recovery') {
                flash('warn', 'Accesso con un codice di recupero: te ne restano ' . mfa_recovery_left((int)$u['id'])
                    . '. Se hai cambiato telefono, usa «Sostituisci app» qui sotto.');
                redirect(card_url($u));
            }
            redirect('/');
        },
        'GET /login/setup' => function () {
            $u = pending_user();
            if (!$u || $u['mfa_secret'] !== null) redirect('/login');
            if (!enroll_target()) enroll_start((int)$u['id']);
            $later = mfa_ip_trusted($u, client_ip())
                ? '<form method="post" action="/login/later" class="inline">' . csrf_field() . '<button class="btn small">Più tardi</button></form>' : '';
            page('Associa un\'app di autenticazione', '<div class="card narrow"><p>Per entrare, l\'utente <strong>' . h($u['username'])
                . '</strong> deve associare un\'app che genera i codici di accesso.</p>' . enroll_form($u, '/login/setup')
                . '<div class="buttons">' . $later . '<form method="post" action="/login/cancel" class="inline">' . csrf_field()
                . '<button class="btn small">Annulla</button></form></div></div>');
        },
        'POST /login/setup' => function () {
            $u = pending_user();
            if (!$u || $u['mfa_secret'] !== null || !enroll_target()) redirect('/login');
            $codes = enroll_finish($u, true);
            if ($codes === null) redirect('/login/setup');
            complete_login($u, 'code');
            audit('mfa-enroll', $u['username'] . ' (al login)', true);
            show_recovery($u, $codes);
        },
        'POST /login/later' => function () {
            $u = pending_user();
            if (!$u || $u['mfa_secret'] !== null || !mfa_ip_trusted($u, client_ip())) redirect('/login');
            complete_login($u, 'ip');
            flash('warn', 'Non hai ancora associato un\'app di autenticazione: da un altro indirizzo IP sarà obbligatorio. Puoi farlo dalla tua scheda in «Utenti pannello».');
            redirect('/');
        },
        'POST /login/cancel' => function () {
            unset($_SESSION['pending'], $_SESSION['enroll']);
            redirect('/login');
        },
        'GET /mfa/qr' => function () {
            $u = enroll_target();
            // Durante l'accesso solo per l'utente che sta entrando
            if (!$u || (!current_user() && (int)(pending_user()['id'] ?? 0) !== (int)$u['id'])) { http_response_code(404); return; }
            $png = mfa_qr_png(mfa_uri(hex2bin($_SESSION['enroll']['secret']), $u['username']));
            if ($png === null) { http_response_code(500); return; }
            header('Content-Type: image/png');
            header('Cache-Control: no-store');
            echo $png;
        },
        'POST /logout' => function () {
            audit('logout', '', true);
            $_SESSION = [];
            session_destroy();
            redirect('/login');
        },
        'GET /users' => function () {
            $rows = '';
            foreach (db()->query('SELECT * FROM users ORDER BY username')->fetchAll() as $u) {
                $me = $u['username'] === current_user();
                $rows .= '<tr><td><a href="' . h(card_url($u)) . '">' . h($u['username']) . '</a>' . ($me ? ' <span class="badge">tu</span>' : '') . '</td><td>' . h($u['created'])
                    . '</td><td>' . h($u['last_login'] ?? '-') . '</td><td>' . badge($u['mfa_secret'] !== null, 'associata', 'da associare')
                    . ($u['trusted_ips'] !== '' ? ' <small>con IP senza codice</small>' : '') . '</td><td class="actions">'
                    . ($me ? '' : button_form('/users/delete', ['username' => $u['username']], 'Elimina', 'danger', 'Eliminare l\'utente ' . $u['username'] . '?'))
                    . '</td></tr>';
            }
            $log = '';
            foreach (db()->query('SELECT * FROM audit ORDER BY id DESC LIMIT 50') as $a) {
                $log .= '<tr><td>' . h($a['ts']) . '</td><td>' . h($a['username']) . '</td><td>' . h($a['ip']) . '</td><td>'
                    . h($a['action']) . '</td><td><code>' . h($a['detail']) . '</code></td><td>' . badge((bool)$a['ok'], 'ok', 'errore') . '</td></tr>';
            }
            page('Utenti pannello', (mfa_on() ? '' : MFA_OFF_NOTE) . '
<div class="grid2 wide-left">
<section class="card"><h2>Utenti</h2>
<table><tr><th>Utente</th><th>Creato</th><th>Ultimo accesso</th><th>App MFA</th><th></th></tr>' . $rows . '</table></section>
<section class="card"><h2>Nuovo utente</h2>
<form method="post" action="/users/add">' . csrf_field() . '
<label>Utente <input name="username" pattern="[a-zA-Z0-9._-]{3,32}" required></label>
<label>Password (min. 10 caratteri) <input type="password" name="password" minlength="10" required autocomplete="new-password"></label>
<button class="btn primary">Crea</button></form>
<h2>Cambia la tua password</h2>
<form method="post" action="/users/password">' . csrf_field() . '
<label>Password attuale <input type="password" name="current" required autocomplete="current-password"></label>
<label>Nuova password <input type="password" name="password" minlength="10" required autocomplete="new-password"></label>
<button class="btn">Aggiorna</button></form></section>
</div>
<section class="card"><h2>Ultime operazioni</h2>
<table><tr><th>Quando</th><th>Utente</th><th>IP</th><th>Azione</th><th>Dettagli</th><th>Esito</th></tr>' . $log . '</table></section>');
        },
        // --------------------------------------------- scheda utente --
        'GET /users/view' => function () {
            $u = card_user(get('u'));
            $me = $u['username'] === current_user();
            $has = $u['mfa_secret'] !== null;
            $ips = $_SESSION['form_ips'] ?? str_replace(' ', "\n", $u['trusted_ips']);
            unset($_SESSION['form_ips']);
            $hidden = csrf_field() . '<input type="hidden" name="username" value="' . h($u['username']) . '">';
            $left = mfa_recovery_left((int)$u['id']);
            page('Utente ' . $u['username'], (mfa_on() ? '' : MFA_OFF_NOTE) . '
<div class="grid2">
<section class="card"><h2>App di autenticazione</h2>
<dl><dt>Stato</dt><dd>' . badge($has, 'associata', 'da associare') . '</dd>'
. ($has ? '<dt>Associata il</dt><dd>' . h($u['mfa_since']) . ' UTC</dd><dt>Codici di recupero</dt><dd>' . $left . ' rimasti'
    . ($left < 3 ? ' <span class="badge off">creane di nuovi</span>' : '') . '</dd>' : '') . '
<dt>Ultimo accesso</dt><dd>' . h($u['last_login'] ?? '-') . '</dd></dl>'
. ($me ? '' : '<p class="muted">Associa l\'app solo con ' . h($u['username']) . ' presente: chi vede il codice QR può copiarlo. Altrimenti lo farà al prossimo accesso.</p>') . '
<form method="post" action="/users/mfa/start">' . $hidden . confirm_fields() . '
<div class="buttons"><button class="btn primary">' . ($has ? 'Sostituisci app' : 'Associa app') . '</button>'
. ($has ? '<button class="btn" formaction="/users/mfa/recovery">Nuovi codici di recupero</button>
<button class="btn danger" formaction="/users/mfa/reset">Azzera associazione</button>' : '') . '</div>'
. ($has ? '<p class="muted">«Azzera associazione» toglie app e codici di recupero e chiude le sessioni aperte: al prossimo accesso andrà associata di nuovo.</p>' : '') . '</form></section>
<section class="card"><h2>IP senza codice</h2>
<p>Da questi indirizzi basta la password. Indica solo indirizzi fissi e, se puoi, singoli computer: da qui l\'account è meno protetto.</p>
<form method="post" action="/users/mfa/ips">' . $hidden . '
<label>IP o reti, uno per riga <textarea name="ips" id="mfa-ips" rows="5" placeholder="192.168.1.10&#10;192.168.1.0/28">' . h($ips) . '</textarea></label>
<p><button type="button" class="btn small" id="add-ip" data-ip="' . h(client_ip()) . '">Aggiungi il mio IP attuale (' . h(client_ip()) . ')</button></p>'
. confirm_fields() . '<button class="btn primary">Salva</button></form></section>
</div>
<script nonce="' . csp_nonce() . '">
document.getElementById("add-ip").addEventListener("click", function () {
  var t = document.getElementById("mfa-ips"), ip = this.getAttribute("data-ip"), l = t.value.split(/\s+/).filter(Boolean);
  if (l.indexOf(ip) < 0) l.push(ip);
  t.value = l.join("\n");
});
</script>', ['Utenti pannello' => '/users', $u['username'] => '']);
        },
        'POST /users/mfa/start' => function () {
            $u = card_user(post('username'));
            confirm_check(card_url($u));
            enroll_start((int)$u['id']);
            redirect('/users/mfa/setup');
        },
        'GET /users/mfa/setup' => function () {
            $u = enroll_target();
            if (!$u) { flash('error', 'Associazione scaduta: ricomincia.'); redirect('/users'); }
            page('Associa un\'app a ' . $u['username'], '<div class="card narrow">'
                . ($u['mfa_secret'] !== null ? '<p>L\'app attuale resta valida finché non confermi quella nuova.</p>' : '')
                . enroll_form($u, '/users/mfa/confirm') . '<p><a class="btn small" href="' . h(card_url($u)) . '">Annulla</a></p></div>',
                ['Utenti pannello' => '/users', $u['username'] => card_url($u), 'App' => '']);
        },
        'POST /users/mfa/confirm' => function () {
            $u = enroll_target();
            if (!$u) { flash('error', 'Associazione scaduta: ricomincia.'); redirect('/users'); }
            $codes = enroll_finish($u, false);
            if ($codes === null) redirect('/users/mfa/setup');
            unset($_SESSION['enroll']);
            keep_own_session((int)$u['id']);
            audit('mfa-enroll', $u['username'], true);
            show_recovery($u, $codes);
        },
        'POST /users/mfa/recovery' => function () {
            $u = card_user(post('username'));
            confirm_check(card_url($u));
            if ($u['mfa_secret'] === null || mfa_key() === null) { flash('error', 'Prima va associata un\'app.'); redirect(card_url($u)); }
            $codes = mfa_new_recovery((int)$u['id']);
            audit('mfa-recovery', $u['username'], true);
            show_recovery($u, $codes);
        },
        'POST /users/mfa/reset' => function () {
            $u = card_user(post('username'));
            confirm_check(card_url($u));
            mfa_reset((int)$u['id']);
            audit('mfa-reset', $u['username'], true);
            // Se è il proprio utente anche questa sessione si chiude, e si riparte dal login
            flash('ok', 'Associazione di ' . $u['username'] . ' azzerata.');
            redirect(card_url($u));
        },
        'POST /users/mfa/ips' => function () {
            $u = card_user(post('username'));
            $_SESSION['form_ips'] = post('ips');
            confirm_check(card_url($u));
            [$nets, $err, $warn] = mfa_parse_ips(post('ips'));
            if ($err) { flash('error', 'Elenco non salvato.', implode("\n", $err)); redirect(card_url($u)); }
            unset($_SESSION['form_ips']);
            db()->prepare('UPDATE users SET trusted_ips=? WHERE id=?')->execute([implode(' ', $nets), $u['id']]);
            audit('mfa-ips', $u['username'] . ': ' . (implode(' ', $nets) ?: 'nessuno'), true);
            flash('ok', $nets ? 'IP senza codice salvati.' : 'Il codice verrà chiesto da qualsiasi indirizzo.');
            foreach ($warn as $w) flash('warn', 'Attenzione: ' . $w . '.');
            redirect(card_url($u));
        },
        'GET /users/recovery' => function () {
            $r = $_SESSION['recovery_show'] ?? null;
            unset($_SESSION['recovery_show']);
            if (!$r) { flash('warn', 'I codici di recupero si vedono una volta sola. Se non li hai salvati, creane di nuovi dalla scheda dell\'utente.'); redirect('/users'); }
            header('Cache-Control: no-store');
            page('Codici di recupero di ' . $r['user'], '<div class="card narrow">
<p><strong>Salvali adesso: non verranno più mostrati.</strong> Servono per entrare senza il telefono e ognuno vale una volta sola. I codici precedenti non valgono più.</p>
<pre class="log" id="codes">' . h(implode("\n", $r['codes'])) . '</pre>
<div class="buttons"><button type="button" class="btn" id="copy">Copia</button><a class="btn primary" href="/">Li ho salvati</a></div></div>
<script nonce="' . csp_nonce() . '">
document.getElementById("copy").addEventListener("click", function () {
  var b = this;
  navigator.clipboard.writeText(document.getElementById("codes").textContent).then(function () { b.textContent = "Copiati"; }, function () { b.textContent = "Copia non riuscita"; });
});
</script>');
        },
        'POST /users/add' => function () {
            $u = post('username'); $p = (string)($_POST['password'] ?? '');
            if (!preg_match('/^[a-zA-Z0-9._-]{3,32}$/', $u) || strlen($p) < 10) {
                flash('error', 'Nome utente o password non validi.');
            } else {
                try {
                    db()->prepare('INSERT INTO users (username, password) VALUES (?,?)')->execute([$u, password_hash($p, PASSWORD_DEFAULT)]);
                    audit('panel-user-add', $u, true);
                    flash('ok', "Utente $u creato.");
                } catch (PDOException $e) {
                    flash('error', "L'utente $u esiste già.");
                }
            }
            redirect('/users');
        },
        'POST /users/delete' => function () {
            $u = post('username');
            if ($u !== current_user()) {
                delete_user($u);
                audit('panel-user-del', $u, true);
                flash('ok', "Utente $u eliminato.");
            }
            redirect('/users');
        },
        'POST /users/password' => function () {
            $st = db()->prepare('SELECT password FROM users WHERE username=?');
            $st->execute([current_user()]);
            $new = (string)($_POST['password'] ?? '');
            if (!password_verify((string)($_POST['current'] ?? ''), (string)$st->fetchColumn())) {
                flash('error', 'Password attuale errata.');
            } elseif (strlen($new) < 10) {
                flash('error', 'La nuova password deve avere almeno 10 caratteri.');
            } else {
                db()->prepare('UPDATE users SET password=? WHERE username=?')->execute([password_hash($new, PASSWORD_DEFAULT), current_user()]);
                revoke_sessions((int)$_SESSION['uid']);
                audit('panel-password', current_user(), true);
                flash('ok', 'Password aggiornata. Le altre sessioni aperte con il tuo utente sono state chiuse.');
            }
            redirect('/users');
        },
    ],
];
