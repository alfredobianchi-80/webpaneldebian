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

function mail_size(int $kb): string {
    return $kb >= 1048576 ? round($kb / 1048576, 1) . ' GB' : ($kb >= 1024 ? round($kb / 1024, 1) . ' MB' : $kb . ' KB');
}

return [
    'id' => 'mail', 'title' => 'Posta', 'path' => '/mail', 'order' => 30,
    'enabled' => fn() => (server_info()['mail'] ?? 'no') === 'yes',
    'routes' => [
        'GET /mail' => function () {
            $rows = '';
            foreach (helper_rows(['mail-domain-list']) as [$name, $active, $users, $aliases, $created]) {
                $rows .= '<tr><td><a href="/mail/domain?d=' . h(urlencode($name)) . '"><b>' . h($name) . '</b></a></td><td>'
                    . h($users) . '</td><td>' . h($aliases) . '</td><td>' . badge($active === '1') . '</td><td>' . h($created) . '</td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="5" class="muted">Nessun dominio di posta.</td></tr>';
            page('Posta', '
<div class="grid2 wide-left">
<section class="card"><h2>Domini</h2><table><tr><th>Dominio</th><th>Caselle</th><th>Alias</th><th>Stato</th><th>Creato</th></tr>'
                . $rows . '</table></section>
<section class="card"><h2>Nuovo dominio</h2>
<form method="post" action="/mail/domain-add" data-busy>' . csrf_field() . '
<label>Dominio <input name="domain" placeholder="esempio.it" required></label>
<button class="btn primary">Aggiungi</button></form>
<p class="muted">Viene creata anche la chiave DKIM; i record DNS da pubblicare compaiono nella pagina del dominio.</p>
<p class="muted">Server di posta: <code>' . h(cfg('mail_hostname', '')) . '</code><br>IMAP 993 (SSL) · SMTP 587 (STARTTLS) o 465 (SSL)</p>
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
            foreach (helper_rows(['mail-user-list', $d]) as [$email, $quota, $active, $created]) {
                $f = ['domain' => $d, 'email' => $email];
                $u = $usage[$email] ?? ['used' => 0, 'pct' => 0];
                $pct = (int)$quota > 0 ? min(100, $u['pct']) : 0;
                $bar = (int)$quota > 0 ? '<div class="bar' . ($pct >= 90 ? ' full' : '') . '"><i style="width:' . $pct . '%"></i></div><small>' . $pct . '% della quota</small>' : '';
                $users .= '<tr><td><b>' . h($email) . '</b><br><small>creata ' . h($created) . '</small></td>'
                    . '<td>' . h(mail_size($u['used'])) . $bar . '</td>'
                    . '<td><form method="post" action="/mail/user-quota" class="inline">' . csrf_field()
                    . '<input type="hidden" name="domain" value="' . h($d) . '"><input type="hidden" name="email" value="' . h($email) . '">'
                    . '<input type="number" name="quota" min="0" value="' . h($quota) . '" class="num"> MB <button class="btn small">OK</button></form></td>'
                    . '<td>' . badge($active === '1') . '</td><td class="actions">'
                    . '<details class="inline-details"><summary class="btn small">Password</summary>'
                    . '<form method="post" action="/mail/user-passwd">' . csrf_field()
                    . '<input type="hidden" name="domain" value="' . h($d) . '"><input type="hidden" name="email" value="' . h($email) . '">'
                    . '<input type="password" name="password" minlength="10" placeholder="vuota = generata" autocomplete="new-password">'
                    . '<button class="btn small primary">Imposta</button></form></details>'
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
            page($d, '
<div class="grid2 wide-left">
<section class="card"><h2>Caselle</h2>
<table><tr><th>Indirizzo</th><th>Occupato</th><th>Quota</th><th>Stato</th><th></th></tr>' . $users . '</table>
<p class="muted">Quota 0 = illimitata. A casella piena i nuovi messaggi vengono rifiutati e il mittente riceve un avviso.</p></section>
<section class="card"><h2>Nuova casella</h2>
<form method="post" action="/mail/user-add" data-busy>' . csrf_field() . '<input type="hidden" name="domain" value="' . h($d) . '">
<label>Indirizzo <span class="addon"><input name="local" pattern="[a-zA-Z0-9._%+-]+" required><span>@' . h($d) . '</span></span></label>
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label>
<label>Quota MB (0 = illimitata) <input type="number" name="quota" min="0" value="0"></label>
<button class="btn primary">Crea casella</button></form></section>
</div>
<div class="grid2 wide-left">
<section class="card"><h2>Alias e inoltri</h2>
<table><tr><th>Da</th><th>A</th><th></th></tr>' . $aliases . '</table></section>
<section class="card"><h2>Nuovo alias</h2>
<form method="post" action="/mail/alias-add">' . csrf_field() . '<input type="hidden" name="domain" value="' . h($d) . '">
<label>Da <span class="addon"><input name="local" placeholder="vuoto = tutti (catch-all)" pattern="[a-zA-Z0-9._%+-]*"><span>@' . h($d) . '</span></span></label>
<label>A <input type="email" name="destination" required placeholder="destinatario@dominio.it"></label>
<button class="btn primary">Aggiungi</button></form></section>
</div>
<section class="card"><h2>Record DNS da pubblicare</h2><pre class="log">' . h(trim(preg_replace('/^\[INFO\].*\R?/m', '', $dns['out'] ?: $dns['err']))) . '</pre></section>
<details class="danger-zone card"><summary>Elimina dominio</summary>
<p>Elimina il dominio con tutte le caselle, gli alias e la chiave DKIM. I messaggi restano su disco.</p>'
                . button_form('/mail/domain-del', ['domain' => $d], 'Elimina ' . $d, 'danger', "Eliminare $d con tutte le caselle e gli alias?")
                . '</details>', ['Posta' => '/mail', $d => '']);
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
