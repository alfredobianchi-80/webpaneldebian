<?php
/**
 * Gestione utenti del pannello da riga di comando (da eseguire come root).
 *   php panel-user.php add <utente> [password]   (senza password: generata)
 *   php panel-user.php passwd <utente> [password]
 *   php panel-user.php del <utente>
 *   php panel-user.php list
 */
declare(strict_types=1);
if (PHP_SAPI !== 'cli') exit(1);
require __DIR__ . '/../app/core.php';

function gen(): string { return rtrim(strtr(base64_encode(random_bytes(12)), '+/', 'Ab'), '='); }

[$cmd, $user, $pass] = [$argv[1] ?? '', $argv[2] ?? '', $argv[3] ?? ''];
switch ($cmd) {
    case 'add':
    case 'passwd':
        if (!preg_match('/^[a-zA-Z0-9._-]{3,32}$/', $user)) { fwrite(STDERR, "Nome utente non valido\n"); exit(1); }
        $generated = $pass === '';
        if ($generated) $pass = gen();
        if (strlen($pass) < 10) { fwrite(STDERR, "Password troppo corta (min. 10)\n"); exit(1); }
        $hash = password_hash($pass, PASSWORD_DEFAULT);
        if ($cmd === 'add') {
            db()->prepare('INSERT INTO users (username, password) VALUES (?,?) ON CONFLICT(username) DO UPDATE SET password=excluded.password')->execute([$user, $hash]);
        } else {
            $st = db()->prepare('UPDATE users SET password=? WHERE username=?'); $st->execute([$hash, $user]);
            if ($st->rowCount() === 0) { fwrite(STDERR, "Utente $user non trovato\n"); exit(1); }
        }
        echo $generated ? "$user:$pass\n" : "ok\n";
        break;
    case 'del':
        db()->prepare('DELETE FROM users WHERE username=?')->execute([$user]);
        echo "ok\n";
        break;
    case 'list':
        foreach (db()->query('SELECT username, created, last_login FROM users ORDER BY username') as $r) {
            echo $r['username'], "\t", $r['created'], "\t", $r['last_login'] ?? '-', "\n";
        }
        break;
    default:
        fwrite(STDERR, "Uso: php panel-user.php add|passwd|del|list <utente> [password]\n");
        exit(1);
}
