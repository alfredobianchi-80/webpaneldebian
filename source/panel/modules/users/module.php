<?php
/** Modulo: login, logout e utenti del pannello */
declare(strict_types=1);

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
            if (try_login(post('username'), (string)($_POST['password'] ?? ''))) redirect('/');
            flash('error', login_blocked() ? 'Troppi tentativi falliti: riprova tra 15 minuti.' : 'Utente o password errati.');
            redirect('/login');
        },
        'POST /logout' => function () {
            audit('logout', '', true);
            $_SESSION = [];
            session_destroy();
            redirect('/login');
        },
        'GET /users' => function () {
            $rows = '';
            foreach (db()->query('SELECT username, created, last_login FROM users ORDER BY username') as $u) {
                $me = $u['username'] === current_user();
                $rows .= '<tr><td>' . h($u['username']) . ($me ? ' <span class="badge">tu</span>' : '') . '</td><td>' . h($u['created'])
                    . '</td><td>' . h($u['last_login'] ?? '-') . '</td><td class="actions">'
                    . ($me ? '' : button_form('/users/delete', ['username' => $u['username']], 'Elimina', 'danger', 'Eliminare l\'utente ' . $u['username'] . '?'))
                    . '</td></tr>';
            }
            $log = '';
            foreach (db()->query('SELECT * FROM audit ORDER BY id DESC LIMIT 50') as $a) {
                $log .= '<tr><td>' . h($a['ts']) . '</td><td>' . h($a['username']) . '</td><td>' . h($a['ip']) . '</td><td>'
                    . h($a['action']) . '</td><td><code>' . h($a['detail']) . '</code></td><td>' . badge((bool)$a['ok'], 'ok', 'errore') . '</td></tr>';
            }
            page('Utenti pannello', '
<div class="grid2">
<section class="card"><h2>Utenti</h2>
<table><tr><th>Utente</th><th>Creato</th><th>Ultimo accesso</th><th></th></tr>' . $rows . '</table></section>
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
                db()->prepare('DELETE FROM users WHERE username=?')->execute([$u]);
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
                audit('panel-password', current_user(), true);
                flash('ok', 'Password aggiornata.');
            }
            redirect('/users');
        },
    ],
];
