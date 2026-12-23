<?php
/** Modulo: posta elettronica (domini, caselle, alias) tramite mail-admin.sh */
declare(strict_types=1);

function mail_domain_param(): string {
    $d = strtolower($_POST['domain'] ?? $_GET['d'] ?? '');
    if (!preg_match(RE_DOMAIN, $d)) { flash('error', 'Dominio non valido.'); redirect('/mail'); }
    return $d;
}
function mail_back(string $d): never { redirect('/mail/domain?d=' . urlencode($d)); }

function mail_new_password(): array {
    $p = (string)($_POST['password'] ?? '');
    if ($p === '') {
        $alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
        for ($i = 0; $i < 16; $i++) $p .= $alphabet[random_int(0, strlen($alphabet) - 1)];
        return [$p, true];
    }
    return [$p, false];
}

/** Protocolli gestiti: imap, pop3, smtp (invio con autenticazione; la ricezione è sempre attiva) */
const MAIL_PROTOCOLS = ['imap' => 'IMAP', 'pop3' => 'POP3', 'smtp' => 'SMTP (invio)'];
function mail_proto_list(string $csv): array {
    return $csv === '-' || $csv === '' ? [] : array_values(array_intersect(array_keys(MAIL_PROTOCOLS), explode(',', $csv)));
}
function mail_proto_label(array $l): string {
    return $l ? implode(', ', array_map(fn($p) => MAIL_PROTOCOLS[$p], $l)) : 'nessuno';
}
/** Protocolli scelti con le caselle di spunta (solo quelli ammessi) */
function mail_proto_post(string $k = 'proto'): array {
    $in = array_map('strval', (array)($_POST[$k] ?? []));
    return array_values(array_intersect(array_keys(MAIL_PROTOCOLS), $in));
}
function mail_user_param(): string {
    $e = strtolower(trim((string)($_POST['email'] ?? $_GET['e'] ?? '')));
    if (!preg_match(RE_EMAIL, $e)) { flash('error', 'Casella non valida.'); redirect('/mail'); }
    return $e;
}
function mail_user_back(string $e, string $anchor = ''): never { redirect('/mail/user?e=' . urlencode($e) . $anchor); }
/** Dati della casella dal suo dominio: [email, quota, attivo, creato, esclusi] o null */
function mail_user_row(string $e): ?array {
    foreach (helper_rows(['mail-user-list', substr($e, strpos($e, '@') + 1)]) as $r) if ($r[0] === $e) return $r;
    return null;
}
function mail_domain_protocols(string $d): array {
    foreach (helper_rows(['mail-domain-list']) as $r) if ($r[0] === $d) return mail_proto_list($r[5] ?? 'imap,pop3,smtp');
    return [];
}
const MAIL_MODES = ['first' => 'solo alla prima email di ogni mittente', 'all' => 'a ogni email ricevuta'];
function mail_dt_label(string $dt): string {
    $t = strtotime($dt);
    return $t ? date('d/m/Y H:i', $t) : $dt;
}

function mail_size(int $kb): string {
    return $kb >= 1048576 ? round($kb / 1048576, 1) . ' GB' : ($kb >= 1024 ? round($kb / 1024, 1) . ' MB' : $kb . ' KB');
}

return [
    'id' => 'mail', 'title' => 'Posta', 'path' => '/mail', 'order' => 30,
    'enabled' => fn() => (server_info()['mail'] ?? 'no') === 'yes',
    'access' => [
        'GET /mail' => 'mail.view', 'POST /mail/domain-add' => 'mail.manage', 'POST /mail/domain-del' => 'mail.manage',
        'GET /mail/domain' => 'mail.view', 'POST /mail/domain-quota-alerts' => 'mail.manage', 'POST /mail/quota-notify' => 'mail.manage',
        'POST /mail/domain-protocols' => 'mail.manage', 'GET /mail/user' => 'mail.view', 'POST /mail/user-protocols' => 'mail.manage',
        'POST /mail/autoreply-save' => 'mail.manage', 'POST /mail/autoreply-del' => 'mail.manage', 'POST /mail/user-add' => 'mail.manage',
        'POST /mail/user-passwd' => 'mail.manage', 'POST /mail/user-toggle' => 'mail.manage', 'POST /mail/user-quota' => 'mail.manage',
        'POST /mail/user-del' => 'mail.manage', 'POST /mail/alias-add' => 'mail.manage', 'POST /mail/alias-del' => 'mail.manage',
    ],
    'routes' => [
        'GET /mail' => function () {
            $rows = '';
            foreach (helper_rows(['mail-domain-list']) as $r) {
                [$name, $active, $users, $aliases, $created] = $r;
                $rows .= '<tr><td><a href="/mail/domain?d=' . h(urlencode($name)) . '"><b>' . h($name) . '</b></a></td><td>'
                    . h($users) . '</td><td>' . h($aliases) . '</td><td><small>' . h(mail_proto_label(mail_proto_list($r[5] ?? 'imap,pop3,smtp'))) . '</small></td>'
                    . '<td>' . badge($active === '1') . '</td><td>' . h($created) . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="6" class="muted">Nessun dominio di posta.</td></tr>';
            page('Posta', '
<div class="grid2 wide-left">
<section class="card"><h2>Domini</h2><table><tr><th>Dominio</th><th>Caselle</th><th>Alias</th><th>Protocolli</th><th>Stato</th><th>Creato</th></tr>'
                . $rows . '</table></section>
<section class="card">' . only('/mail/domain-add', '<h2>Nuovo dominio</h2>
<form method="post" action="/mail/domain-add" data-busy>' . csrf_field() . '
<label>Dominio <input name="domain" placeholder="esempio.it" required></label>
<button class="btn primary">Aggiungi</button></form>
<p class="muted">Viene creata anche la chiave DKIM; i record DNS da pubblicare compaiono nella pagina del dominio.</p>') . '
<p class="muted">Server di posta: <code>' . h(cfg('mail_hostname', '')) . '</code><br>IMAP 993 (SSL) · POP3 995 (SSL) · SMTP 587 (STARTTLS) o 465 (SSL)</p>
</section></div>');
        },

        'POST /mail/domain-add' => function () {
            $d = mail_domain_param();
            if (run_action("Aggiunta dominio $d", ['mail', 'domain-add', $d])) mail_back($d);
            redirect('/mail');
        },
        'POST /mail/domain-del' => function () {
            $d = mail_domain_param();
            run_action("Eliminazione dominio $d", ['mail', 'domain-del', $d]);
            redirect('/mail');
        },

        'GET /mail/domain' => function () {
            $d = mail_domain_param();
            $usage = [];
            foreach (helper_rows(['mail-usage', $d]) as $r) $usage[$r[0]] = ['used' => (int)($r[1] ?? 0), 'pct' => (int)($r[3] ?? 0)];
            $users = '';
            $dproto = mail_domain_protocols($d);
            foreach (helper_rows(['mail-user-list', $d]) as $ur) {
                [$email, $quota, $active, $created] = $ur;
                $eff = array_values(array_diff($dproto, mail_proto_list($ur[4] ?? '-')));
                $f = ['domain' => $d, 'email' => $email];
                $u = $usage[$email] ?? ['used' => 0, 'pct' => 0];
                $pct = (int)$quota > 0 ? min(100, $u['pct']) : 0;
                $attrs = filter_row([
                    'indirizzo' => $email,
                    'proto' => $eff ?: ['none'],
                    'usato' => (string)($u['used'] * 1024),
                    'quota' => (int)$quota > 0 ? (string)((int)$quota * 1048576) : '',
                    'quotatipo' => (int)$quota > 0 ? 'yes' : 'no',
                    'pct' => (int)$quota > 0 ? (string)$u['pct'] : '',
                    'stato' => $active === '1' ? 'on' : 'off',
                ]);
                $bar = (int)$quota > 0 ? usage_bar($pct) . '<small>' . $pct . '% della quota</small>' : '';
                $users .= '<tr' . $attrs . '><td><a href="/mail/user?e=' . h(urlencode($email)) . '"><b>' . h($email) . '</b></a><br><small>'
                    . h(mail_proto_label($eff)) . ' · creata ' . h($created) . '</small></td>'
                    . '<td>' . h(mail_size($u['used'])) . $bar . '</td>'
                    . '<td>' . (!can_do('/mail/user-quota') ? ((int)$quota > 0 ? h($quota) . ' MB' : 'illimitata') : '<form method="post" action="/mail/user-quota" class="inline">' . csrf_field()
                    . '<input type="hidden" name="domain" value="' . h($d) . '"><input type="hidden" name="email" value="' . h($email) . '">'
                    . '<input type="number" name="quota" min="0" value="' . h($quota) . '" class="num"> MB <button class="btn small">OK</button></form>') . '</td>'
                    . '<td>' . badge($active === '1') . '</td><td class="actions">'
                    . only('/mail/user-passwd', '<details class="inline-details"><summary class="btn small">Password</summary>'
                    . '<form method="post" action="/mail/user-passwd">' . csrf_field()
                    . '<input type="hidden" name="domain" value="' . h($d) . '"><input type="hidden" name="email" value="' . h($email) . '">'
                    . '<input type="password" name="password" minlength="10" placeholder="vuota = generata" autocomplete="new-password">'
                    . '<button class="btn small primary">Imposta</button></form></details>')
                    . ($active === '1' ? button_form('/mail/user-toggle', $f + ['on' => '0'], 'Disattiva', 'small warn')
                                       : button_form('/mail/user-toggle', $f + ['on' => '1'], 'Attiva', 'small'))
                    . button_form('/mail/user-del', $f, 'Elimina', 'small danger', "Eliminare la casella $email? I messaggi restano su disco.")
                    . '</td></tr>';
            }
            if ($users === '') $users = '<tr><td colspan="5" class="muted">Nessuna casella.</td></tr>';
            $aliases = '';
            foreach (helper_rows(['mail-alias-list', $d]) as [$src, $dst, $active]) {
                $aliases .= '<tr><td>' . h($src) . '</td><td>→ ' . h($dst) . '</td><td class="actions">'
                    . button_form('/mail/alias-del', ['domain' => $d, 'source' => $src, 'destination' => $dst], 'Elimina', 'small danger', "Eliminare l'alias $src → $dst?")
                    . '</td></tr>';
            }
            if ($aliases === '') $aliases = '<tr><td colspan="3" class="muted">Nessun alias.</td></tr>';
            $dns = helper(['mail', 'dns', $d]);
            $qa = helper_rows(['mail', 'domain-quota-alerts', $d])[0] ?? ['80', '95'];
            page($d, '
<div class="grid2 wide-left">
<section class="card"><h2>Caselle</h2>' . ($users !== '' && str_contains($users, ' data-row') ? filter_bar('mail-users', [
                ['key' => 'indirizzo', 'label' => 'Indirizzo', 'type' => 'text'],
                ['key' => 'proto', 'label' => 'Protocolli', 'type' => 'multi', 'options' => MAIL_PROTOCOLS + ['none' => 'nessuno (solo ricezione)']],
                ['key' => 'usato', 'label' => 'Occupato (MB)', 'type' => 'range', 'unit' => 1048576],
                ['key' => 'quotatipo', 'label' => 'Quota', 'type' => 'multi', 'options' => ['yes' => 'con quota', 'no' => 'illimitata']],
                ['key' => 'quota', 'label' => 'Quota (MB)', 'type' => 'range', 'unit' => 1048576],
                ['key' => 'pct', 'label' => '% della quota', 'type' => 'range', 'unit' => 1, 'placeholder' => 'es. 80..'],
                ['key' => 'stato', 'label' => 'Stato', 'type' => 'multi', 'options' => ['on' => 'attiva', 'off' => 'disattivata']],
            ]) : '') . '
<table id="mail-users"><tr><th>Indirizzo</th><th>Occupato</th><th>Quota</th><th>Stato</th><th></th></tr>' . $users . '</table>
<p class="muted">Quota 0 = illimitata. A casella piena i nuovi messaggi vengono rifiutati e il mittente riceve un avviso.
Apri una casella per i protocolli e il risponditore automatico.</p></section>' . only('/mail/user-add', '
<section class="card"><h2>Nuova casella</h2>
<form method="post" action="/mail/user-add" data-busy>' . csrf_field() . '<input type="hidden" name="domain" value="' . h($d) . '">
<label>Indirizzo <span class="addon"><input name="local" pattern="[a-zA-Z0-9._%+-]+" required><span>@' . h($d) . '</span></span></label>
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<label>Quota MB (0 = illimitata) <input type="number" name="quota" min="0" value="0"></label>
<button class="btn primary">Crea casella</button></form></section>') . '
</div>
<div class="grid2 wide-left">
<section class="card"><h2>Alias e inoltri</h2>
<table><tr><th>Da</th><th>A</th><th></th></tr>' . $aliases . '</table></section>' . only('/mail/alias-add', '
<section class="card"><h2>Nuovo alias</h2>
<form method="post" action="/mail/alias-add">' . csrf_field() . '<input type="hidden" name="domain" value="' . h($d) . '">
<label>Da <span class="addon"><input name="local" placeholder="vuoto = tutti (catch-all)" pattern="[a-zA-Z0-9._%+-]*"><span>@' . h($d) . '</span></span></label>
<label>A <input type="email" name="destination" required placeholder="destinatario@dominio.it"></label>
<button class="btn primary">Aggiungi</button></form></section>') . '
</div>
<section class="card"><h2>Protocolli del dominio</h2>' . (!can_do('/mail/domain-protocols') ? '<p>' . h(mail_proto_label($dproto)) . '</p></section>' : '
<form method="post" action="/mail/domain-protocols" data-busy>' . csrf_field() . '<input type="hidden" name="domain" value="' . h($d) . '">
<div class="buttons">' . implode(' ', array_map(fn($k, $l) => '<label class="check"><input type="checkbox" name="proto[]" value="' . $k . '"'
                    . (in_array($k, $dproto, true) ? ' checked' : '') . '> ' . h($l) . '</label>', array_keys(MAIL_PROTOCOLS), MAIL_PROTOCOLS)) . '</div>
<p class="muted">Protocolli con cui le caselle del dominio possono collegarsi. SMTP è l\'invio di posta con utente e password:
la ricezione è sempre attiva. Nella pagina di ogni casella si possono escludere altri protocolli.</p>
<button class="btn primary">Salva protocolli</button></form></section>') . '
<section class="card" id="quota-alerts"><h2>Avvisi di spazio delle caselle</h2>' . (!can_do('/mail/domain-quota-alerts')
                    ? '<p>Casella quasi piena: ' . h($qa[0] ?? '80') . '% della quota · casella piena: ' . h($qa[1] ?? '95') . '% <small class="muted">(0 = nessun avviso)</small></p>' : '
<form method="post" action="/mail/domain-quota-alerts" data-busy>' . csrf_field() . '<input type="hidden" name="domain" value="' . h($d) . '">
<div class="buttons">
<label>Casella quasi piena <span class="addon"><input type="number" name="warn" min="0" max="100" class="num" value="' . h($qa[0] ?? '80') . '" required><span>% della quota</span></span></label>
<label>Casella piena <span class="addon"><input type="number" name="full" min="0" max="100" class="num" value="' . h($qa[1] ?? '95') . '" required><span>% della quota</span></span></label>
</div>
<p class="muted">Ogni 10 minuti il server controlla lo spazio delle caselle che hanno una quota: quando una casella supera una
soglia riceve un messaggio di avviso. L\'avviso parte una volta sola e riparte se lo spazio torna sotto la soglia e poi la
supera di nuovo. 0 = nessun avviso.</p>
<button class="btn primary">Salva soglie</button></form>')
                . button_form('/mail/quota-notify', ['domain' => $d], 'Controlla ora', 'small') . '</section>
<section class="card"><h2>Record DNS da pubblicare</h2><pre class="log">' . h(trim(preg_replace('/^\[INFO\].*\R?/m', '', $dns['out'] ?: $dns['err']))) . '</pre></section>' . only('/mail/domain-del', '
<details class="danger-zone card"><summary>Elimina dominio</summary>
<p>Elimina il dominio con tutte le caselle, gli alias e la chiave DKIM. I messaggi restano su disco.</p>'
                . button_form('/mail/domain-del', ['domain' => $d], 'Elimina ' . $d, 'danger', "Eliminare $d con tutte le caselle e gli alias?")
                . '</details>'), ['Posta' => '/mail', $d => '']);
        },

        'POST /mail/domain-quota-alerts' => function () {
            $d = mail_domain_param();
            $w = post('warn'); $f = post('full');
            if (!preg_match('/^\d{1,3}$/', $w) || !preg_match('/^\d{1,3}$/', $f) || (int)$w > 100 || (int)$f > 100) {
                flash('error', 'Soglie non valide: inserisci due percentuali da 0 a 100 (0 = nessun avviso).');
            } elseif ((int)$w > 0 && (int)$f > 0 && (int)$w >= (int)$f) {
                flash('error', 'La soglia di casella quasi piena deve essere minore di quella di casella piena.');
            } else {
                run_action("Avvisi di spazio del dominio $d", ['mail', 'domain-quota-alerts', $d, (string)(int)$w, (string)(int)$f]);
            }
            mail_back($d);
        },
        'POST /mail/quota-notify' => function () {
            $d = mail_domain_param();
            run_action('Controllo dello spazio delle caselle', ['mail', 'quota-notify']);
            mail_back($d);
        },
        'POST /mail/domain-protocols' => function () {
            $d = mail_domain_param();
            $l = mail_proto_post();
            run_action("Protocolli del dominio $d", ['mail', 'domain-protocols', $d, $l ? implode(',', $l) : 'none']);
            mail_back($d);
        },

        'GET /mail/user' => function () {
            $e = mail_user_param();
            $d = substr($e, strpos($e, '@') + 1);
            $u = mail_user_row($e);
            if (!$u) { flash('error', "La casella $e non esiste."); redirect('/mail'); }
            $dproto = mail_domain_protocols($d);
            $deny = mail_proto_list($u[4] ?? '-');
            $eff = array_values(array_diff($dproto, $deny));
            // ----- protocolli
            $checks = '';
            foreach (MAIL_PROTOCOLS as $k => $l) {
                $inDom = in_array($k, $dproto, true);
                $checks .= '<label class="check"><input type="checkbox" name="proto[]" value="' . $k . '"'
                    . ($inDom && !in_array($k, $deny, true) ? ' checked' : '') . ($inDom ? '' : ' disabled') . '> ' . h($l)
                    . ($inDom ? '' : ' <small class="muted">(non attivo nel dominio)</small>') . '</label>';
            }
            // ----- ultimo avviso di spazio
            $qn = helper_rows(['mail', 'quota-notice', $e])[0] ?? ['0', '0', '0', '-'];
            $notice = (int)$u[1] > 0 && ($qn[3] ?? '-') !== '-'
                ? '<dt>Ultimo avviso</dt><dd>casella ' . ((int)$qn[1] === 2 ? 'piena' : 'quasi piena')
                  . ' (' . h($qn[2]) . '%), inviato il ' . h(mail_dt_label($qn[3]))
                  . ((int)$qn[0] < (int)$qn[1] ? ' <small class="muted">· ora lo spazio è sotto la soglia</small>' : '') . '</dd>'
                : '';
            // ----- risponditore
            $canAr = can_do('/mail/autoreply-save');
            $periods = helper_rows(['mail', 'autoreply-list', $e]);
            $rows = ''; $now = null; $next = null;
            foreach ($periods as $p) {
                if (count($p) < 6) continue;
                [$id, $st, $en, $mode, $state, $n] = $p;
                if ($state === 'attivo') $now = $p;
                if ($state === 'programmato' && $next === null) $next = $p;
                $badge = ['attivo' => '<span class="badge ok">attivo ora</span>', 'programmato' => '<span class="badge run">programmato</span>',
                    'concluso' => '<span class="badge off">concluso</span>'][$state] ?? h($state);
                $rows .= '<tr><td>' . h(mail_dt_label($st)) . '</td><td>' . h(mail_dt_label($en)) . '</td><td>' . h(MAIL_MODES[$mode] ?? $mode) . '</td>'
                    . '<td class="num">' . h($n) . '</td><td>' . $badge . '</td><td class="actions">'
                    . '<a class="btn small" href="/mail/user?e=' . h(urlencode($e)) . '&p=' . h($id) . '#autoreply-form">' . ($canAr ? 'Modifica' : 'Dettagli') . '</a> '
                    . button_form('/mail/autoreply-del', ['email' => $e, 'id' => $id], 'Elimina', 'small danger', 'Eliminare il periodo dal ' . mail_dt_label($st) . '?')
                    . '</td></tr>';
            }
            $status = $now ? '<div class="flash ok"><strong>Risponditore attivo</strong> fino al ' . h(mail_dt_label($now[2])) . '.</div>'
                : ($next ? '<div class="flash warn"><strong>Risponditore non attivo.</strong> Il prossimo periodo inizia il ' . h(mail_dt_label($next[1])) . '.</div>'
                         : '<p class="muted">Nessun periodo programmato: il risponditore non è attivo.</p>');
            // ----- modulo del periodo (nuovo, modifica o bozza dopo un errore)
            $pid = preg_match('/^[0-9]{1,10}$/', get('p')) ? get('p') : '';
            $f = ['id' => '', 'start' => '', 'end' => '', 'mode' => 'first', 'rules' => [['sender' => '*', 'subject' => '', 'body' => '']]];
            if (isset($_SESSION['autoreply_draft']) && $_SESSION['autoreply_draft']['email'] === $e) {
                $f = $_SESSION['autoreply_draft']; $pid = $f['id'];
            } elseif ($pid !== '') {
                $r = helper(['mail', 'autoreply-show', $e, $pid]);
                if ($r['ok']) {
                    $f = ['id' => $pid, 'start' => '', 'end' => '', 'mode' => 'first', 'rules' => []];
                    foreach (preg_split('/\R/', trim($r['out'])) as $l) {
                        $c = explode("\t", $l);
                        if ($c[0] === 'period' && count($c) >= 5) { $f['start'] = str_replace(' ', 'T', $c[2]); $f['end'] = str_replace(' ', 'T', $c[3]); $f['mode'] = $c[4]; }
                        if ($c[0] === 'rule' && count($c) >= 4) {
                            $f['rules'][] = ['sender' => $c[1], 'subject' => $c[2] === '-' ? '' : (string)base64_decode($c[2]), 'body' => (string)base64_decode($c[3])];
                        }
                    }
                } else { flash('error', 'Periodo non trovato.'); $pid = ''; }
            }
            unset($_SESSION['autoreply_draft']);
            $ruleRow = fn(array $r) => '<tr class="rule"><td><input name="rule_sender[]" value="' . h($r['sender']) . '" placeholder="*" required data-label="Mittente"></td>'
                . '<td><input name="rule_subject[]" value="' . h($r['subject']) . '" placeholder="Re: oggetto originale" maxlength="200"></td>'
                . '<td><textarea name="rule_body[]" rows="4" required data-label="Testo della risposta">' . h($r['body']) . '</textarea></td>'
                . '<td><button type="button" class="btn small" data-rule-del title="Togli la regola">✕</button></td></tr>';
            $rulesHtml = implode('', array_map($ruleRow, $f['rules'] ?: [['sender' => '*', 'subject' => '', 'body' => '']]));
            $modeOpts = '';
            foreach (MAIL_MODES as $k => $l) $modeOpts .= '<option value="' . $k . '"' . ($f['mode'] === $k ? ' selected' : '') . '>' . h(ucfirst($l)) . '</option>';
            $form = '<form method="post" action="/mail/autoreply-save" id="autoreply-form" class="card" data-busy data-validate novalidate>' . csrf_field()
                . '<input type="hidden" name="email" value="' . h($e) . '"><input type="hidden" name="id" value="' . h($pid) . '">
<h2>' . ($pid !== '' ? 'Modifica periodo' : 'Nuovo periodo') . '</h2>
<div class="row"><label>Inizio <input type="datetime-local" name="start" value="' . h($f['start']) . '" required></label>
<label>Fine <input type="datetime-local" name="end" value="' . h($f['end']) . '" required></label>
<label>Rispondi <select name="mode">' . $modeOpts . '</select></label></div>
<p class="muted">Ora del server. Il risponditore si attiva da solo all\'inizio e si spegne alla fine; a ogni nuovo periodo
l\'elenco dei mittenti a cui ha già risposto riparte da zero. I periodi di una casella non possono sovrapporsi.</p>
<h3>Risposte per mittente</h3>
<table class="rules"><tr><th>Mittente</th><th>Oggetto</th><th>Testo della risposta</th><th></th></tr>' . $rulesHtml . '</table>
<template id="rule-tpl">' . $ruleRow(['sender' => '', 'subject' => '', 'body' => '']) . '</template>
<p><button type="button" class="btn small" data-rule-add>+ Aggiungi regola</button></p>
<p class="muted">Mittente: <code>io@miaposta.it</code> (indirizzo esatto) · <code>@miaposta.it</code> (dominio, compresi i sottodomini)
· <code>*.it</code> (dominio di primo livello) · <code>*</code> (tutti gli altri). Se più regole valgono per lo stesso mittente si usa
la più precisa, in quest\'ordine. Oggetto vuoto = «Re: » e l\'oggetto del messaggio ricevuto.
Non si risponde a mailing list, messaggi automatici e avvisi di mancata consegna.</p>
<div class="buttons"><button class="btn primary">Salva periodo</button>'
                . ($pid !== '' ? ' <a class="btn" href="/mail/user?e=' . h(urlencode($e)) . '#autoreply">Annulla modifica</a>' : '') . '</div></form>
<script nonce="' . csp_nonce() . '">
(function () {
  var f = document.getElementById("autoreply-form"), tb = f.querySelector("table.rules tbody") || f.querySelector("table.rules");
  f.addEventListener("click", function (ev) {
    if (ev.target.closest("[data-rule-add]")) {
      if (f.querySelectorAll("tr.rule").length >= 30) return;
      tb.insertAdjacentHTML("beforeend", document.getElementById("rule-tpl").innerHTML);
      var rows = f.querySelectorAll("tr.rule"); rows[rows.length - 1].querySelector("input").focus();
    }
    var del = ev.target.closest("[data-rule-del]");
    if (del && f.querySelectorAll("tr.rule").length > 1) del.closest("tr").remove();
  });
})();
</script>';
            if (!$canAr) {   // sola lettura: solo le risposte del periodo scelto
                $rulesHtml = implode('', array_map(fn($r) => '<tr><td><code>' . h($r['sender']) . '</code></td><td>' . ($r['subject'] === '' ? '<span class="muted">Re: oggetto originale</span>' : h($r['subject']))
                    . '</td><td>' . nl2br(h($r['body'])) . '</td></tr>', $f['rules']));
                $form = $pid === '' ? '' : '<section class="card" id="autoreply-form"><h2>Risposte del periodo dal ' . h(mail_dt_label($f['start'])) . ' al ' . h(mail_dt_label($f['end'])) . '</h2>
<table class="rules"><tr><th>Mittente</th><th>Oggetto</th><th>Testo della risposta</th></tr>' . $rulesHtml . '</table></section>';
            }
            page($e, '
<div class="grid2">
<section class="card"><h2>Casella</h2><dl>
<dt>Stato</dt><dd>' . badge($u[2] === '1') . '</dd>
<dt>Quota</dt><dd>' . ((int)$u[1] > 0 ? h($u[1]) . ' MB' : 'illimitata') . '</dd>' . $notice . '
<dt>Protocolli attivi</dt><dd>' . h(mail_proto_label($eff)) . '</dd>
<dt>Creata</dt><dd>' . h($u[3]) . '</dd></dl>
<p><a href="/mail/domain?d=' . h(urlencode($d)) . '">← Tutte le caselle di ' . h($d) . '</a></p></section>' . only('/mail/user-protocols', '
<section class="card"><h2>Protocolli della casella</h2>
<form method="post" action="/mail/user-protocols" data-busy>' . csrf_field() . '<input type="hidden" name="email" value="' . h($e) . '">
<div class="buttons">' . $checks . '</div>
<p class="muted">Togli la spunta per escludere un protocollo per questa casella. Si possono scegliere solo i protocolli attivi
nel dominio (<a href="/mail/domain?d=' . h(urlencode($d)) . '">impostali qui</a>). La ricezione della posta resta sempre attiva.</p>
<button class="btn primary">Salva protocolli</button></form></section>') . '</div>
<section class="card" id="autoreply"><h2>Risponditore automatico</h2>' . $status
                . ($rows !== '' ? '<table><tr><th>Inizio</th><th>Fine</th><th>Risponde</th><th class="num">Regole</th><th>Stato</th><th></th></tr>' . $rows . '</table>' : '')
                . '</section>' . $form,
                ['Posta' => '/mail', $d => '/mail/domain?d=' . urlencode($d), $e => '']);
        },

        'POST /mail/user-protocols' => function () {
            $e = mail_user_param();
            $d = substr($e, strpos($e, '@') + 1);
            $u = mail_user_row($e);
            if (!$u) { flash('error', "La casella $e non esiste."); redirect('/mail'); }
            $dproto = mail_domain_protocols($d);
            // Esclusi: protocolli del dominio senza spunta, più le esclusioni già salvate per i protocolli non attivi nel dominio
            $keep = array_diff(mail_proto_list($u[4] ?? '-'), $dproto);
            $deny = array_values(array_intersect(array_keys(MAIL_PROTOCOLS), array_merge($keep, array_diff($dproto, mail_proto_post()))));
            run_action("Protocolli di $e", ['mail', 'user-protocols', $e, $deny ? implode(',', $deny) : 'none']);
            mail_user_back($e);
        },

        'POST /mail/autoreply-save' => function () {
            $e = mail_user_param();
            $id = preg_match('/^[0-9]{1,10}$/', post('id')) ? post('id') : '';
            $senders = (array)($_POST['rule_sender'] ?? []); $subjects = (array)($_POST['rule_subject'] ?? []); $bodies = (array)($_POST['rule_body'] ?? []);
            $rules = [];
            foreach ($senders as $i => $snd) {
                $snd = preg_replace('/\s+/', '', (string)$snd); $sub = trim(preg_replace('/[\r\n\t]+/', ' ', (string)($subjects[$i] ?? '')));
                $body = str_replace("\r\n", "\n", (string)($bodies[$i] ?? ''));
                if ($snd === '' && $sub === '' && trim($body) === '') continue;
                $rules[] = ['sender' => $snd === '' ? '*' : $snd, 'subject' => $sub, 'body' => $body];
            }
            $dt = fn(string $v) => preg_match('/^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})/', $v, $m) ? "$m[1] $m[2]" : '';
            $start = $dt(post('start')); $end = $dt(post('end')); $mode = post('mode') === 'all' ? 'all' : 'first';
            $draft = ['email' => $e, 'id' => $id, 'start' => post('start'), 'end' => post('end'), 'mode' => $mode,
                'rules' => array_slice($rules, 0, 30)];
            $err = '';
            if ($start === '' || $end === '') $err = 'Indica data e ora di inizio e di fine.';
            elseif (!$rules) $err = 'Serve almeno una regola con il testo della risposta.';
            if ($err === '') {
                $in = "$start\t$end\t$mode\n";
                foreach ($rules as $r) $in .= $r['sender'] . "\t" . ($r['subject'] === '' ? '-' : base64_encode($r['subject'])) . "\t" . base64_encode($r['body']) . "\n";
                $args = ['mail', 'autoreply-save', $e]; if ($id !== '') $args[] = $id;
                if (run_action('Risponditore di ' . $e, $args, $in)) mail_user_back($e, '#autoreply');
            } else flash('error', $err);
            $_SESSION['autoreply_draft'] = $draft;
            mail_user_back($e, '#autoreply-form');
        },
        'POST /mail/autoreply-del' => function () {
            $e = mail_user_param();
            $id = post('id');
            if (preg_match('/^[0-9]{1,10}$/', $id)) run_action('Eliminazione periodo del risponditore di ' . $e, ['mail', 'autoreply-del', $e, $id]);
            mail_user_back($e, '#autoreply');
        },

        'POST /mail/user-add' => function () {
            $d = mail_domain_param();
            $email = strtolower(post('local')) . '@' . $d;
            if (!preg_match(RE_EMAIL, $email)) { flash('error', 'Indirizzo non valido.'); mail_back($d); }
            [$pw, $generated] = mail_new_password();
            if (strlen($pw) < 10) { flash('error', 'La password deve avere almeno 10 caratteri.'); mail_back($d); }
            if (run_action("Creazione casella $email", ['mail', 'user-add', $email], $pw . "\n")) {
                $q = (int)post('quota', '0');
                if ($q > 0) helper(['mail', 'user-quota', $email, (string)$q]);
                if ($generated) flash('ok', "Password generata per $email: $pw", 'Copiala ora: non verrà più mostrata.');
            }
            mail_back($d);
        },
        'POST /mail/user-passwd' => function () {
            $d = mail_domain_param(); $email = strtolower(post('email'));
            [$pw, $generated] = mail_new_password();
            if (strlen($pw) < 10) { flash('error', 'La password deve avere almeno 10 caratteri.'); mail_back($d); }
            if (run_action("Password di $email", ['mail', 'user-passwd', $email], $pw . "\n") && $generated) {
                flash('ok', "Nuova password per $email: $pw", 'Copiala ora: non verrà più mostrata.');
            }
            mail_back($d);
        },
        'POST /mail/user-toggle' => function () {
            $d = mail_domain_param(); $email = strtolower(post('email'));
            $on = post('on') === '1';
            run_action(($on ? 'Attivazione ' : 'Disattivazione ') . $email, ['mail', $on ? 'user-enable' : 'user-disable', $email]);
            mail_back($d);
        },
        'POST /mail/user-quota' => function () {
            $d = mail_domain_param(); $email = strtolower(post('email'));
            run_action("Quota di $email", ['mail', 'user-quota', $email, (string)max(0, (int)post('quota', '0'))]);
            mail_back($d);
        },
        'POST /mail/user-del' => function () {
            $d = mail_domain_param(); $email = strtolower(post('email'));
            run_action("Eliminazione casella $email", ['mail', 'user-del', $email]);
            mail_back($d);
        },
        'POST /mail/alias-add' => function () {
            $d = mail_domain_param();
            $local = strtolower(post('local'));
            $src = ($local === '' ? '' : $local) . '@' . $d;
            run_action("Alias $src", ['mail', 'alias-add', $src, strtolower(post('destination'))]);
            mail_back($d);
        },
        'POST /mail/alias-del' => function () {
            $d = mail_domain_param();
            run_action('Eliminazione alias ' . post('source'), ['mail', 'alias-del', strtolower(post('source')), strtolower(post('destination'))]);
            mail_back($d);
        },
    ],
];
