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

/** Chi sta operando può confermare con il codice dell'app (altrimenti, come unica prova, si usa la password) */
function confirm_by_code(): bool { return mfa_on() && current_row()['mfa_secret'] !== null; }
/** Serve una conferma? Per il proprio utente e per gli amministratori; mai per gestire gli altri utenti */
function confirm_needed(array $u): bool { return is_me($u) || is_admin((int)$u['id']); }

/** Codice di chi sta operando. $onAdmin: il campo serve solo se nel modulo si sceglie il gruppo Amministratori */
function confirm_fields(bool $onAdmin = false): string {
    return '<div class="confirm"' . ($onAdmin ? ' data-confirm-admin="' . admin_group_id() . '"' : '') . '>' . (confirm_by_code()
        ? '<label>Il tuo codice MFA per autorizzazione modifica <input name="confirm_code" autocomplete="one-time-code" maxlength="12" required></label>'
        : '<label>La tua password <input type="password" name="confirm_password" autocomplete="current-password" required></label>')
        . ($onAdmin ? '<p class="muted">Serve per creare o nominare un amministratore.</p>' : '') . '</div>';
}
/** Mostra il campo di confirm_fields(true) solo quando la casella Amministratori è scelta */
function confirm_script(): string {
    return '<script nonce="' . csp_nonce() . '">
document.querySelectorAll("[data-confirm-admin]").forEach(function (box) {
  var f = box.closest("form"), c = f.querySelector("input[name=\"groups[]\"][value=\"" + box.getAttribute("data-confirm-admin") + "\"]");
  function upd() { box.hidden = !c.checked; box.querySelector("input").required = c.checked; }
  c.addEventListener("change", upd); upd();
});
</script>';
}

/** Verifica confirm_fields(); se non va, avvisa e torna a $back */
function confirm_check(string $back): void {
    $me = current_row();
    if (confirm_by_code()) {
        if (in_array($res = mfa_check($me, post('confirm_code')), ['ok', 'recovery'], true)) return;
        $err = mfa_error($res);
    } elseif (login_blocked()) {
        $err = 'Troppi tentativi falliti: riprova tra 15 minuti.';
    } elseif (!password_verify((string)($_POST['confirm_password'] ?? ''), $me['password'])) {
        login_fail();
        $err = 'La tua password non è corretta.';
    } else {
        return;
    }
    audit('panel-confirm', $back, false);
    flash('error', $err);
    redirect($back);
}
/** Conferma solo se si sta agendo sul proprio utente o su un amministratore */
function confirm_card(array $u): void { if (confirm_needed($u)) confirm_check(card_url($u)); }

function is_me(array $u): bool { return (int)$u['id'] === (int)($_SESSION['uid'] ?? 0); }
/** Utente indicato dal modulo o dall'indirizzo: il proprio, oppure uno qualsiasi per gli amministratori */
function card_user(string $name): array {
    $u = db_row('SELECT * FROM users WHERE username=?', [$name]);
    if ((!$u || !is_me($u)) && !can('users.manage')) deny();
    if (!$u) { flash('error', 'Utente non trovato.'); redirect('/users'); }
    return $u;
}
function card_url(array $u): string { return is_me($u) ? '/profile' : '/users/view?u=' . rawurlencode($u['username']); }
/** Percorso in alto: «Utenti pannello» solo a chi può aprirla */
function card_crumbs(array $u, array $more = []): array {
    return (can('users.manage') ? ['Sistema' => '/system', 'Utenti pannello' => '/users'] : []) + [is_me($u) ? 'Il tuo profilo' : $u['username'] => $more ? card_url($u) : ''] + $more;
}
/** Utente di un'associazione avviata dalla scheda; ricontrolla che si possa ancora agire su di lui */
function enroll_card_user(): array {
    $u = enroll_target();
    if (!$u) { flash('error', 'Associazione scaduta: ricomincia.'); redirect('/profile'); }
    return card_user($u['username']);
}

/** Caselle dei gruppi e delle autorizzazioni dirette */
function rights_fields(array $groups, array $perms, bool $lockAdmin = false): string {
    $g = '';
    foreach (db()->query('SELECT * FROM panel_groups ORDER BY builtin DESC, name')->fetchAll() as $x) {
        $lock = $lockAdmin && (int)$x['builtin'] === 1;
        $g .= '<label class="check"><input type="checkbox" name="groups[]" value="' . (int)$x['id'] . '"' . (in_array((int)$x['id'], $groups, true) ? ' checked' : '')
            . ($lock ? ' disabled' : '') . '><span>' . h($x['name']) . '<small>' . h($x['description']) . ($lock ? ' · non puoi toglierlo a te stesso' : '') . '</small></span></label>';
    }
    return '<div class="perms"><h3>Gruppi</h3>' . $g . '<h3>Autorizzazioni date solo a questo utente</h3>' . perm_fields($perms) . '</div>';
}
function perm_fields(array $perms): string {
    $p = '';
    foreach (PERMS as $k => [$title, $desc]) {
        $p .= '<label class="check"><input type="checkbox" name="perms[]" value="' . h($k) . '"' . (in_array($k, $perms, true) ? ' checked' : '')
            . '><span>' . h($title) . '<small>' . h($desc) . '</small></span></label>';
    }
    return $p;
}
function rights_post(): array {
    return [array_values(array_unique(array_map('intval', (array)($_POST['groups'] ?? [])))),
            array_values(array_intersect(array_keys(PERMS), array_map('strval', (array)($_POST['perms'] ?? []))))];
}
/** Che cosa può fare un utente e da dove arriva ogni diritto */
function rights_summary(int $uid): string {
    $p = perms_of($uid);
    if (isset($p['*'])) return '<p>Amministratore: può fare tutto.</p>';
    if (!$p) return '<div class="flash warn"><strong>Nessuna autorizzazione.</strong> ' . ($uid === (int)$_SESSION['uid']
        ? 'Chiedi a un amministratore del pannello di assegnartele.' : 'L\'utente può entrare, ma vede solo il proprio profilo.') . '</div>';
    $l = '';
    foreach (PERMS as $k => [$title, $desc]) if (isset($p[$k])) {
        $src = array_map(fn($s) => $s === '' ? 'assegnata all\'utente' : 'gruppo ' . $s, $p[$k]);
        $l .= '<li><b>' . h($title) . '</b>: ' . h($desc) . ' <small class="muted">(' . h(implode(', ', $src)) . ')</small></li>';
    }
    return '<ul>' . $l . '</ul>';
}
function user_groups(int $uid): array {
    $st = db()->prepare('SELECT group_id FROM group_members WHERE user_id=?'); $st->execute([$uid]);
    return array_map('intval', $st->fetchAll(PDO::FETCH_COLUMN));
}
function user_direct(int $uid): array {
    $st = db()->prepare('SELECT perm FROM user_perms WHERE user_id=?'); $st->execute([$uid]);
    return $st->fetchAll(PDO::FETCH_COLUMN);
}
function group_param(): array {
    $g = db_row('SELECT * FROM panel_groups WHERE id=?', [(int)($_POST['id'] ?? $_GET['id'] ?? 0)]);
    if (!$g) { flash('error', 'Gruppo non trovato.'); redirect('/users#groups'); }
    return $g;
}
/** Nome e descrizione di un gruppo dal modulo; null dopo aver mostrato l'errore */
function group_post(): ?array {
    $n = preg_replace('/\s+/u', ' ', post('name')) ?? ''; $d = mb_substr(preg_replace('/\s+/u', ' ', post('description')) ?? '', 0, 200);
    if (!preg_match('/^[\p{L}\p{N}][\p{L}\p{N} ._-]{1,39}$/u', $n)) {
        flash('error', 'Nome del gruppo non valido: da 2 a 40 lettere, numeri, spazi, punti o trattini.'); return null;
    }
    return [$n, $d];
}
function save_group_perms(int $id, array $perms): void {
    db()->prepare('DELETE FROM group_perms WHERE group_id=?')->execute([$id]);
    $st = db()->prepare('INSERT INTO group_perms (group_id, perm) VALUES (?,?)');
    foreach ($perms as $p) $st->execute([$id, $p]);
}

/** Scheda di un utente: è anche la pagina «Il tuo profilo» */
function user_card(array $u): void {
    $me = is_me($u);
    $admin = can('users.manage');
    $uid = (int)$u['id'];
    $has = $u['mfa_secret'] !== null;
    $ips = $_SESSION['form_ips'] ?? str_replace(' ', "\n", $u['trusted_ips']);
    unset($_SESSION['form_ips']);
    $hidden = csrf_field() . '<input type="hidden" name="username" value="' . h($u['username']) . '">';
    $left = mfa_recovery_left($uid);
    $confirm = confirm_needed($u) ? confirm_fields() : '';
    $must = (int)$u['must_change'] === 1;
    $rights = '<section class="card" id="rights"><h2>Diritti</h2>' . rights_summary($uid)
        . ($admin ? '<form method="post" action="/users/rights">' . $hidden . rights_fields(user_groups($uid), user_direct($uid), $me)
            . '<p class="muted">I diritti si sommano e valgono da subito, anche per chi è già collegato.</p>' . ($confirm ?: confirm_fields(true)) . '<button class="btn primary">Salva diritti</button></form>' : '') . '</section>';
    $changed = '<p>Ultimo cambio: ' . ($u['password_changed'] !== null ? h($u['password_changed']) . ' UTC' : 'non registrato') . '.</p>';
    $password = $me ? '<section class="card" id="password"><h2>Cambia la tua password</h2>' . $changed . '
<form method="post" action="/users/password">' . csrf_field() . '
<label>Nuova password (min. 10 caratteri) <input type="password" name="password" minlength="10" required autocomplete="new-password"></label>
' . $confirm . '<button class="btn primary">Aggiorna</button></form></section>'
        : '<section class="card" id="password"><h2>Password</h2>' . $changed . '
<form method="post" action="/users/password-set">' . $hidden . '
<label>Nuova password (min. 10 caratteri, vuota = resta quella attuale) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<label class="check"><input type="checkbox" name="must_change" value="1"' . ($must ? ' checked' : '') . '> Cambio password al prossimo accesso</label>
<p class="muted">Una nuova password chiude le sessioni aperte dell\'utente.</p>' . $confirm . '<button class="btn primary">Salva</button></form></section>';
    $delete = $me ? '' : '<details class="danger-zone card" id="delete"' . ($confirm !== '' ? ' open' : '') . '><summary>Elimina utente</summary>
<form method="post" action="/users/delete" data-confirm="Eliminare l\'utente ' . h($u['username']) . '?">' . $hidden . $confirm . '
<button class="btn danger">Elimina ' . h($u['username']) . '</button></form></details>';
    page($me ? 'Il tuo profilo' : 'Utente ' . $u['username'], (mfa_on() ? '' : MFA_OFF_NOTE) . '
<div class="grid2">
<div><section class="card"><h2>App di autenticazione</h2>
<dl>' . ($me ? '<dt>Utente</dt><dd>' . h($u['username']) . '</dd>' : '') . '<dt>Stato</dt><dd>' . badge($has, 'associata', 'da associare') . '</dd>'
. ($has ? '<dt>Associata il</dt><dd>' . h($u['mfa_since']) . ' UTC</dd><dt>Codici di recupero</dt><dd>' . $left . ' rimasti'
    . ($left < 3 ? ' <span class="badge off">creane di nuovi</span>' : '') . '</dd>' : '') . '
<dt>Ultimo accesso</dt><dd>' . h($u['last_login'] ?? '-') . '</dd></dl>'
. ($me ? '' : '<p class="muted">Associa l\'app solo con ' . h($u['username']) . ' presente: chi vede il codice QR può copiarlo. Altrimenti lo farà al prossimo accesso.</p>') . '
<form method="post" action="/users/mfa/start">' . $hidden . $confirm . '
<div class="buttons"><button class="btn primary">' . ($has ? 'Sostituisci app' : 'Associa app') . '</button>'
. ($has ? '<button class="btn" formaction="/users/mfa/recovery">Nuovi codici di recupero</button>'
    . only('/users/mfa/reset', '<button class="btn danger" formaction="/users/mfa/reset">Azzera associazione</button>') : '') . '</div>'
. ($has && $admin ? '<p class="muted">«Azzera associazione» toglie app e codici di recupero e chiude le sessioni aperte: al prossimo accesso andrà associata di nuovo.</p>' : '') . '</form></section>
<section class="card"><h2>IP senza codice</h2>
<p>Da questi indirizzi basta la password.' . ($admin ? ' Indica solo indirizzi fissi e, se puoi, singoli computer: da qui l\'account è meno protetto.' : ' Li imposta un amministratore.') . '</p>'
. ($admin ? '<form method="post" action="/users/mfa/ips">' . $hidden . '
<label>IP o reti, uno per riga <textarea name="ips" id="mfa-ips" rows="5" placeholder="192.168.1.10&#10;192.168.1.0/28">' . h($ips) . '</textarea></label>
<p><button type="button" class="btn small" id="add-ip" data-ip="' . h(client_ip()) . '">Aggiungi il mio IP attuale (' . h(client_ip()) . ')</button></p>'
. $confirm . '<button class="btn primary">Salva</button></form>
<script nonce="' . csp_nonce() . '">
document.getElementById("add-ip").addEventListener("click", function () {
  var t = document.getElementById("mfa-ips"), ip = this.getAttribute("data-ip"), l = t.value.split(/\s+/).filter(Boolean);
  if (l.indexOf(ip) < 0) l.push(ip);
  t.value = l.join("\n");
});
</script>' : ($u['trusted_ips'] === '' ? '<p class="muted">Nessuno: il codice serve sempre.</p>' : '<p><code>' . h($u['trusted_ips']) . '</code></p>')) . '</section></div>
<div>' . $rights . $password . $delete . '</div>
</div>' . confirm_script(), card_crumbs($u));
}

function show_recovery(array $u, array $codes): never {
    $_SESSION['recovery_show'] = ['user' => $u['username'], 'codes' => $codes];
    redirect('/users/recovery');
}

const MFA_OFF_NOTE = '<div class="flash warn"><strong>L\'autenticazione a due fattori è spenta per tutti (PANEL_MFA in server.conf).</strong></div>';

return [
    'id' => 'users', 'title' => 'Utenti pannello', 'path' => '/users', 'order' => 90,
    'menu' => false, 'parent' => 'system',   // si apre come scheda di Sistema (sys_tabs)
    'access' => [
        'GET /login' => 'public', 'POST /login' => 'public', 'GET /login/code' => 'public', 'POST /login/code' => 'public',
        'GET /login/setup' => 'public', 'POST /login/setup' => 'public', 'POST /login/later' => 'public', 'POST /login/cancel' => 'public',
        'GET /login/password' => 'self', 'POST /login/password' => 'self',
        'GET /mfa/qr' => 'public', 'POST /logout' => 'self', 'GET /users' => 'users.manage', 'GET /users/view' => 'users.manage',
        'GET /profile' => 'self', 'POST /users/mfa/start' => 'self', 'GET /users/mfa/setup' => 'self', 'POST /users/mfa/confirm' => 'self',
        'POST /users/mfa/recovery' => 'self', 'POST /users/mfa/reset' => 'users.manage', 'POST /users/mfa/ips' => 'users.manage',
        'GET /users/recovery' => 'self', 'POST /users/add' => 'users.manage', 'POST /users/delete' => 'users.manage',
        'POST /users/password' => 'self', 'POST /users/password-set' => 'users.manage', 'POST /users/rights' => 'users.manage', 'GET /users/group/new' => 'users.manage',
        'GET /users/group' => 'users.manage', 'POST /users/group/save' => 'users.manage', 'POST /users/group/delete' => 'users.manage',
    ],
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
            flash('warn', 'Non hai ancora associato un\'app di autenticazione: da un altro indirizzo IP sarà obbligatorio. Puoi farlo dal tuo profilo (il tuo nome in alto a destra).');
            redirect('/');
        },
        'POST /login/cancel' => function () {
            unset($_SESSION['pending'], $_SESSION['enroll']);
            redirect('/login');
        },
        // ----------------------- password da cambiare (vedi password_pending) --
        'GET /login/password' => function () {
            if (!password_pending()) redirect('/');
            page('Scegli una nuova password', '<div class="card narrow"><p>Prima di continuare, <strong>' . h(current_user()) . '</strong>, devi cambiare la password.</p>
<form method="post" action="/login/password">' . csrf_field() . '
<label>Nuova password (min. 10 caratteri) <input type="password" name="password" minlength="10" required autofocus autocomplete="new-password"></label>
<label>Ripeti la nuova password <input type="password" name="password2" minlength="10" required autocomplete="new-password"></label>
<button class="btn primary">Cambia password</button></form></div>');
        },
        'POST /login/password' => function () {
            if (!password_pending()) redirect('/');
            $me = current_row(); $new = (string)($_POST['password'] ?? '');
            $err = strlen($new) < 10 ? 'La nuova password deve avere almeno 10 caratteri.'
                : ($new !== (string)($_POST['password2'] ?? '') ? 'Le due password non coincidono.'
                : (password_verify($new, $me['password']) ? 'Scegli una password diversa da quella attuale.' : ''));
            if ($err !== '') { flash('error', $err); redirect('/login/password'); }
            set_password((int)$me['id'], $new);
            unset($_SESSION['must_change']);
            audit('panel-password', $me['username'] . ' (al login)', true);
            flash('ok', 'Password aggiornata.');
            redirect('/');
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
                $del = is_admin((int)$u['id'])     // serve il codice: si elimina dalla scheda
                    ? '<a class="btn danger" href="' . h(card_url($u)) . '#delete">Elimina</a>'
                    : button_form('/users/delete', ['username' => $u['username']], 'Elimina', 'danger', 'Eliminare l\'utente ' . $u['username'] . '?');
                $rows .= '<tr><td><a href="' . h(card_url($u)) . '">' . h($u['username']) . '</a>' . ($me ? ' <span class="badge">tu</span>' : '') . '</td><td>' . h($u['created'])
                    . '</td><td>' . h($u['last_login'] ?? '-') . '</td><td>' . h($u['password_changed'] ?? '-')
                    . ((int)$u['must_change'] === 1 ? ' <small>da cambiare al prossimo accesso</small>' : '') . '</td><td>' . badge($u['mfa_secret'] !== null, 'associata', 'da associare')
                    . ($u['trusted_ips'] !== '' ? ' <small>con IP senza codice</small>' : '') . '</td><td>' . h(rights_label((int)$u['id'])) . '</td><td class="actions">'
                    . ($me ? '' : $del)
                    . '</td></tr>';
            }
            $groups = '';
            foreach (db()->query('SELECT g.*, (SELECT COUNT(*) FROM group_members m WHERE m.group_id=g.id) AS n FROM panel_groups g ORDER BY g.builtin DESC, g.name')->fetchAll() as $g) {
                $st = db()->prepare('SELECT perm FROM group_perms WHERE group_id=?'); $st->execute([$g['id']]);
                $pl = array_map(fn($p) => $p === '*' ? 'Tutto' : (PERMS[$p][0] ?? ''), $st->fetchAll(PDO::FETCH_COLUMN));
                $groups .= '<tr><td><a href="/users/group?id=' . (int)$g['id'] . '"><b>' . h($g['name']) . '</b></a><br><small>' . h($g['description']) . '</small></td><td>'
                    . (h(implode(', ', array_filter($pl))) ?: '<span class="muted">nessuna</span>') . '</td><td class="num">' . (int)$g['n'] . '</td></tr>';
            }
            $log = '';
            foreach (db()->query('SELECT * FROM audit ORDER BY id DESC LIMIT 50') as $a) {
                $log .= '<tr><td>' . h($a['ts']) . '</td><td>' . h($a['username']) . '</td><td>' . h($a['ip']) . '</td><td>'
                    . h($a['action']) . '</td><td><code>' . h($a['detail']) . '</code></td><td>' . badge((bool)$a['ok'], 'ok', 'errore') . '</td></tr>';
            }
            page('Sistema', sys_tabs('users') . (mfa_on() ? '' : MFA_OFF_NOTE) . '
<section class="card"><h2>Utenti</h2>
<table><tr><th>Utente</th><th>Creato</th><th>Ultimo accesso</th><th>Cambio password</th><th>App MFA</th><th>Diritti</th><th></th></tr>' . $rows . '</table></section>
<div class="grid2">
<section class="card"><h2>Nuovo utente</h2>
<form method="post" action="/users/add">' . csrf_field() . '
<label>Utente <input name="username" pattern="[a-zA-Z0-9._-]{3,32}" required></label>
<label>Password (min. 10 caratteri) <input type="password" name="password" minlength="10" required autocomplete="new-password"></label>
<label class="check"><input type="checkbox" name="must_change" value="1"> Cambio password al prossimo accesso</label>
' . rights_fields([], []) . confirm_fields(true) . '
<button class="btn primary">Crea</button></form>
<p class="muted">La tua password si cambia dal <a href="/profile">tuo profilo</a>.</p></section>
<section class="card" id="groups"><h2>Gruppi</h2>
<table><tr><th>Gruppo</th><th>Autorizzazioni</th><th class="num">Utenti</th></tr>' . $groups . '</table>
<p class="muted">Un utente può stare in più gruppi: i diritti si sommano.</p>
<p><a class="btn" href="/users/group/new">Nuovo gruppo</a></p></section>
</div>
<section class="card"><h2>Ultime operazioni</h2>
<table><tr><th>Quando</th><th>Utente</th><th>IP</th><th>Azione</th><th>Dettagli</th><th>Esito</th></tr>' . $log . '</table></section>' . confirm_script());
        },
        // --------------------------------------------- scheda utente --
        'GET /users/view' => function () {
            user_card(card_user(get('u')));
        },
        'GET /profile' => function () { user_card(current_row()); },
        'POST /users/mfa/start' => function () {
            $u = card_user(post('username'));
            confirm_card($u);
            enroll_start((int)$u['id']);
            redirect('/users/mfa/setup');
        },
        'GET /users/mfa/setup' => function () {
            $u = enroll_card_user();
            page('Associa un\'app a ' . $u['username'], '<div class="card narrow">'
                . ($u['mfa_secret'] !== null ? '<p>L\'app attuale resta valida finché non confermi quella nuova.</p>' : '')
                . enroll_form($u, '/users/mfa/confirm') . '<p><a class="btn small" href="' . h(card_url($u)) . '">Annulla</a></p></div>',
                card_crumbs($u, ['App' => '']));
        },
        'POST /users/mfa/confirm' => function () {
            $u = enroll_card_user();
            $codes = enroll_finish($u, false);
            if ($codes === null) redirect('/users/mfa/setup');
            unset($_SESSION['enroll']);
            keep_own_session((int)$u['id']);
            audit('mfa-enroll', $u['username'], true);
            show_recovery($u, $codes);
        },
        'POST /users/mfa/recovery' => function () {
            $u = card_user(post('username'));
            confirm_card($u);
            if ($u['mfa_secret'] === null || mfa_key() === null) { flash('error', 'Prima va associata un\'app.'); redirect(card_url($u)); }
            $codes = mfa_new_recovery((int)$u['id']);
            audit('mfa-recovery', $u['username'], true);
            show_recovery($u, $codes);
        },
        'POST /users/mfa/reset' => function () {
            $u = card_user(post('username'));
            confirm_card($u);
            mfa_reset((int)$u['id']);
            audit('mfa-reset', $u['username'], true);
            // Se è il proprio utente anche questa sessione si chiude, e si riparte dal login
            flash('ok', 'Associazione di ' . $u['username'] . ' azzerata.');
            redirect(card_url($u));
        },
        'POST /users/mfa/ips' => function () {
            $u = card_user(post('username'));
            $_SESSION['form_ips'] = post('ips');
            confirm_card($u);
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
            if (!$r) { flash('warn', 'I codici di recupero si vedono una volta sola. Se non li hai salvati, creane di nuovi dalla scheda dell\'utente.'); redirect('/profile'); }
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
            [$groups, $perms] = rights_post();
            if (in_array(admin_group_id(), $groups, true)) confirm_check('/users');
            $u = post('username'); $p = (string)($_POST['password'] ?? '');
            if (!preg_match('/^[a-zA-Z0-9._-]{3,32}$/', $u) || strlen($p) < 10) {
                flash('error', 'Nome utente o password non validi.');
            } else {
                try {
                    db()->prepare('INSERT INTO users (username, password, password_changed, must_change) VALUES (?,?,CURRENT_TIMESTAMP,?)')
                        ->execute([$u, password_hash($p, PASSWORD_DEFAULT), post('must_change') === '1' ? 1 : 0]);
                    $id = (int)db_value('SELECT id FROM users WHERE username=?', [$u]);
                    set_user_rights($id, $groups, $perms);
                    audit('panel-user-add', $u . ': ' . rights_label($id), true);
                    flash('ok', "Utente $u creato. Diritti: " . rights_label($id) . '.');
                } catch (PDOException $e) {
                    flash('error', "L'utente $u esiste già.");
                }
            }
            redirect('/users');
        },
        'POST /users/delete' => function () {
            $row = card_user(post('username')); $u = $row['username'];
            if (!is_me($row)) {
                confirm_card($row);
                $ok = delete_user($u);
                audit('panel-user-del', $u, $ok);
                flash($ok ? 'ok' : 'error', $ok ? "Utente $u eliminato." : "$u è l'ultimo amministratore: non si può eliminare.");
            }
            redirect('/users');
        },
        'POST /users/password' => function () {
            $me = current_row(); $new = (string)($_POST['password'] ?? '');
            if (strlen($new) < 10) { flash('error', 'La nuova password deve avere almeno 10 caratteri.'); redirect('/profile'); }
            confirm_card($me);
            set_password((int)$me['id'], $new);
            audit('panel-password', $me['username'], true);
            flash('ok', 'Password aggiornata. Le altre sessioni aperte con il tuo utente sono state chiuse.');
            redirect('/profile');
        },
        'POST /users/password-set' => function () {
            $u = card_user(post('username')); $new = (string)($_POST['password'] ?? ''); $must = post('must_change') === '1';
            if (is_me($u)) redirect('/profile');
            if ($new !== '' && strlen($new) < 10) { flash('error', 'La nuova password deve avere almeno 10 caratteri.'); redirect(card_url($u)); }
            confirm_card($u);
            if ($new !== '') set_password((int)$u['id'], $new, $must);
            else db()->prepare('UPDATE users SET must_change=? WHERE id=?')->execute([$must ? 1 : 0, $u['id']]);
            audit('panel-password', $u['username'] . ($new !== '' ? ': nuova password' : '') . ($must ? ', da cambiare al prossimo accesso' : ', nessun cambio obbligatorio'), true);
            flash('ok', ($new !== '' ? 'Password di ' . $u['username'] . ' cambiata.' : 'Impostazione salvata.')
                . ($must ? ' Al prossimo accesso ' . $u['username'] . ' dovrà sceglierne una nuova.' : ''));
            redirect(card_url($u));
        },
        // ---------------------------------------------- diritti e gruppi --
        'POST /users/rights' => function () {
            $u = card_user(post('username'));
            [$groups, $perms] = rights_post();
            // Il codice serve se è già amministratore (o è il proprio utente) e per nominarlo
            if (confirm_needed($u) || in_array(admin_group_id(), $groups, true)) confirm_check(card_url($u));
            // Nessuno toglie l'amministrazione a sé stesso: la casella è bloccata e qui viene riaggiunta
            if (is_me($u)) $groups[] = admin_group_id();
            $before = rights_label((int)$u['id']);
            $ok = set_user_rights((int)$u['id'], $groups, $perms);
            audit('panel-rights', $u['username'] . ': ' . $before . ' → ' . rights_label((int)$u['id']), $ok);
            flash($ok ? 'ok' : 'error', $ok ? 'Diritti di ' . $u['username'] . ' salvati: ' . rights_label((int)$u['id']) . '.'
                : $u['username'] . ' è l\'ultimo amministratore: deve restare nel gruppo ' . ADMIN_GROUP . '.');
            redirect(card_url($u) . '#rights');
        },
        'GET /users/group/new' => function () {
            $d = ($_SESSION['group_draft'] ?? []) + ['name' => '', 'description' => '', 'perms' => []];
            unset($_SESSION['group_draft']);
            page('Nuovo gruppo', '<form method="post" action="/users/group/save" class="card narrow">' . csrf_field() . '
<label>Nome <input name="name" maxlength="40" required value="' . h($d['name']) . '"></label>
<label>Descrizione <input name="description" maxlength="200" value="' . h($d['description']) . '"></label>
<div class="perms"><h3>Autorizzazioni</h3>' . perm_fields($d['perms']) . '</div>' . '<button class="btn primary">Crea gruppo</button></form>',
                ['Sistema' => '/system', 'Utenti pannello' => '/users', 'Nuovo gruppo' => '']);
        },
        'GET /users/group' => function () {
            $g = group_param(); $id = (int)$g['id'];
            $st = db()->prepare('SELECT u.id, u.username FROM group_members m JOIN users u ON u.id=m.user_id WHERE m.group_id=? ORDER BY u.username'); $st->execute([$id]);
            $users = $st->fetchAll();
            $list = implode(', ', array_map(fn($u) => '<a href="' . h(card_url($u)) . '">' . h($u['username']) . '</a>', $users));
            $st = db()->prepare('SELECT perm FROM group_perms WHERE group_id=?'); $st->execute([$id]);
            $perms = $st->fetchAll(PDO::FETCH_COLUMN);
            $hidden = csrf_field() . '<input type="hidden" name="id" value="' . $id . '">';
            page('Gruppo ' . $g['name'], '<div class="grid2">
<section class="card"><h2>Autorizzazioni</h2>' . ((int)$g['builtin'] === 1 ? '<p>' . h($g['description']) . '. Questo gruppo non si può modificare né eliminare.</p>' : '
<form method="post" action="/users/group/save">' . $hidden . '
<label>Nome <input name="name" maxlength="40" required value="' . h($g['name']) . '"></label>
<label>Descrizione <input name="description" maxlength="200" value="' . h($g['description']) . '"></label>
<div class="perms">' . perm_fields($perms) . '</div>' . '<button class="btn primary">Salva</button></form>') . '</section>
<section class="card"><h2>Utenti del gruppo</h2><p>' . ($list ?: '<span class="muted">Nessuno.</span>') . '</p>
<p class="muted">Per aggiungere o togliere un utente apri la sua scheda.</p>' . ((int)$g['builtin'] === 1 ? '' : '
<details class="danger-zone"><summary>Elimina gruppo</summary><form method="post" action="/users/group/delete">' . $hidden
                . '<p>' . ($users ? 'Questi utenti perderanno le autorizzazioni del gruppo: <b>' . h(implode(', ', array_column($users, 'username'))) . '</b>.' : 'Nessun utente fa parte di questo gruppo.') . '</p>'
                . '<button class="btn danger">Elimina ' . h($g['name']) . '</button></form></details>') . '</section></div>',
                ['Sistema' => '/system', 'Utenti pannello' => '/users', $g['name'] => '']);
        },
        'POST /users/group/save' => function () {
            $new = post('id') === '';
            $g = $new ? null : group_param();
            $back = $new ? '/users/group/new' : '/users/group?id=' . (int)$g['id'];
            [, $perms] = rights_post();
            if ($new) $_SESSION['group_draft'] = ['name' => mb_substr(post('name'), 0, 40), 'description' => mb_substr(post('description'), 0, 200), 'perms' => $perms];
            if ($g && (int)$g['builtin'] === 1) { flash('error', 'Questo gruppo non si può modificare.'); redirect($back); }
            if (($d = group_post()) === null) redirect($back);
            db()->exec('BEGIN IMMEDIATE');
            try {
                if ($new) db()->prepare('INSERT INTO panel_groups (name, description) VALUES (?,?)')->execute($d);
                else db()->prepare('UPDATE panel_groups SET name=?, description=? WHERE id=?')->execute([$d[0], $d[1], $g['id']]);
                $id = $new ? (int)db()->lastInsertId() : (int)$g['id'];
                save_group_perms($id, $perms);
                db()->exec('COMMIT');
            } catch (PDOException $e) {
                db()->exec('ROLLBACK');
                flash('error', 'Gruppo non salvato: esiste già un gruppo con questo nome.');
                redirect($back);
            }
            unset($_SESSION['group_draft']);
            audit('panel-group', $d[0] . ': ' . (implode(', ', array_map(fn($p) => PERMS[$p][0], $perms)) ?: 'nessuna autorizzazione'), true);
            flash('ok', 'Gruppo ' . $d[0] . ($new ? ' creato.' : ' salvato.'));
            redirect('/users/group?id=' . $id);
        },
        'POST /users/group/delete' => function () {
            $g = group_param();
            if ((int)$g['builtin'] === 1) { flash('error', 'Questo gruppo non si può eliminare.'); redirect('/users#groups'); }
            db()->exec('BEGIN IMMEDIATE');
            foreach (['group_members WHERE group_id', 'group_perms WHERE group_id', 'panel_groups WHERE id'] as $t) db()->prepare("DELETE FROM $t=?")->execute([$g['id']]);
            db()->exec('COMMIT');
            audit('panel-group-del', $g['name'], true);
            flash('ok', 'Gruppo ' . $g['name'] . ' eliminato.');
            redirect('/users#groups');
        },
    ],
];
