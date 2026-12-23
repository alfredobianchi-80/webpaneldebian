<?php
/**
 * Gestione utenti del pannello da riga di comando (da eseguire come root).
 *   php panel-user.php add <utente> [password] [--admin] [--group=NOME]...   (senza password: generata)
 *       senza --admin né --group l'utente entra ma non ha diritti
 *   php panel-user.php make-admin <utente>       lo aggiunge al gruppo Amministratori
 *   php panel-user.php limited                   utenti che non sono amministratori
 *   php panel-user.php passwd <utente> [password]
 *       --must-change (con add e passwd): l'utente dovrà cambiarla al prossimo accesso
 *   php panel-user.php del <utente>
 *   php panel-user.php list
 *   php panel-user.php mfa-status
 *   php panel-user.php mfa-reset <utente> [--clear-ips]
 * Per la MFA usa panel-admin.sh, che chiede conferma.
 */
declare(strict_types=1);
if (PHP_SAPI !== 'cli') exit(1);
require __DIR__ . '/../app/core.php';

function gen(): string { return rtrim(strtr(base64_encode(random_bytes(12)), '+/', 'Ab'), '='); }

$opts = array_values(array_filter(array_slice($argv, 3), fn($a) => $a === '--admin' || $a === '--must-change' || str_starts_with($a, '--group=')));
$argv = array_values(array_diff($argv, $opts));
$must = in_array('--must-change', $opts, true) ? 1 : 0;
$opts = array_values(array_diff($opts, ['--must-change']));
[$cmd, $user, $pass] = [$argv[1] ?? '', $argv[2] ?? '', $argv[3] ?? ''];
switch ($cmd) {
    case 'add':
    case 'passwd':
        if (!preg_match('/^[a-zA-Z0-9._-]{3,32}$/', $user)) { fwrite(STDERR, "Nome utente non valido\n"); exit(1); }
        $generated = $pass === '';
        if ($generated) $pass = gen();
        if (strlen($pass) < 10) { fwrite(STDERR, "Password troppo corta (min. 10)\n"); exit(1); }
        $hash = password_hash($pass, PASSWORD_DEFAULT);
        if ($opts && $cmd !== 'add') { fwrite(STDERR, "--admin e --group valgono solo con add\n"); exit(1); }
        $groups = [];
        foreach ($opts as $o) {
            $g = $o === '--admin' ? admin_group_id() : db_value('SELECT id FROM panel_groups WHERE name=?', [substr($o, 8)]);
            if ($g === null) { fwrite(STDERR, 'Gruppo inesistente: ' . substr($o, 8) . "\n"); exit(1); }
            $groups[] = (int)$g;
        }
        if ($cmd === 'add') {
            db()->prepare('INSERT INTO users (username, password, password_changed, must_change) VALUES (?,?,CURRENT_TIMESTAMP,?) ON CONFLICT(username) DO UPDATE
                SET password=excluded.password, password_changed=excluded.password_changed, must_change=excluded.must_change, session_token=\'\'')->execute([$user, $hash, $must]);
            $id = (int)db_value('SELECT id FROM users WHERE username=?', [$user]);
            foreach ($groups as $g) db()->prepare('INSERT OR IGNORE INTO group_members (group_id, user_id) VALUES (?,?)')->execute([$g, $id]);
            audit('panel-user-add', $user . ': ' . rights_label($id), true, 'console');
            if (!perms_of($id)) fwrite(STDERR, "Attenzione: $user non ha diritti. Assegnali dal pannello, oppure usa --admin o --group=NOME\n");
        } else {
            $st = db()->prepare('UPDATE users SET password=?, password_changed=CURRENT_TIMESTAMP, must_change=?, session_token=\'\' WHERE username=?'); $st->execute([$hash, $must, $user]);
            if ($st->rowCount() === 0) { fwrite(STDERR, "Utente $user non trovato\n"); exit(1); }
        }
        echo $generated ? "$user:$pass\n" : "ok\n";
        break;
    case 'del':
        if (!delete_user($user)) { fwrite(STDERR, "$user è l'ultimo amministratore: crea prima un altro amministratore\n"); exit(1); }
        echo "ok\n";
        break;
    case 'make-admin':
        $id = db_value('SELECT id FROM users WHERE username=?', [$user]);
        if ($id === null) { fwrite(STDERR, "Utente $user non trovato\n"); exit(1); }
        add_admin((int)$id);
        audit('panel-rights', "$user → " . ADMIN_GROUP, true, 'console');
        echo "ok\n";
        break;
    case 'limited':
        foreach (limited_users() as $u) echo $u['username'], "\n";
        break;
    case 'list':
        foreach (db()->query('SELECT id, username, created, last_login FROM users ORDER BY username')->fetchAll() as $r) {
            echo $r['username'], "\t", $r['created'], "\t", $r['last_login'] ?? '-', "\t", rights_label((int)$r['id']), "\n";
        }
        break;
    case 'mfa-status':
        echo "# MFA ", mfa_on() ? 'attiva' : 'spenta (PANEL_MFA="no")', mfa_key() === null ? ', chiave di cifratura mancante' : '', "\n";
        foreach (db()->query('SELECT * FROM users ORDER BY username')->fetchAll() as $r) {
            echo $r['username'], "\t", $r['mfa_secret'] !== null ? 'app associata' : 'nessuna app', "\t", $r['mfa_since'] ?? '-', "\t",
                 mfa_recovery_left((int)$r['id']), "\t", $r['trusted_ips'] ?: '-', "\n";
        }
        break;
    case 'mfa-reset':
        $id = db_value('SELECT id FROM users WHERE username=?', [$user]);
        if ($id === null) { fwrite(STDERR, "Utente $user non trovato\n"); exit(1); }
        mfa_reset((int)$id, $pass === '--clear-ips');
        audit('mfa-reset', $user . ($pass === '--clear-ips' ? ' (anche gli IP)' : ''), true, 'console');
        echo "ok\n";
        break;
    default:
        fwrite(STDERR, "Uso: php panel-user.php add|passwd|del|list|make-admin|limited|mfa-status|mfa-reset <utente> [password]\n");
        exit(1);
}
