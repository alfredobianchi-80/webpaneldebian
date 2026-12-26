<?php
/**
 * Server Panel - nucleo: configurazione, database, sessione, login, CSRF,
 * esecuzione dei comandi privilegiati, moduli e router.
 */
declare(strict_types=1);

const PANEL_ROOT = __DIR__ . '/..';
const PANEL_CONFIG = '/etc/server-setup/panel.php';

$GLOBALS['cfg'] = is_file(PANEL_CONFIG) ? require PANEL_CONFIG : [];
function cfg(string $k, $default = null) { return $GLOBALS['cfg'][$k] ?? $default; }
require_once __DIR__ . '/mfa.php';
require_once __DIR__ . '/perms.php';

// ---------------------------------------------------------------- utilità --
function h($s): string { return htmlspecialchars((string)$s, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }
function redirect(string $path): never { header('Location: ' . $path); exit; }
function post(string $k, string $default = ''): string { return trim((string)($_POST[$k] ?? $default)); }
function get(string $k, string $default = ''): string { return trim((string)($_GET[$k] ?? $default)); }
function client_ip(): string { return $_SERVER['REMOTE_ADDR'] ?? 'cli'; }

function flash(string $type, string $msg, string $detail = ''): void {
    $_SESSION['flash'][] = ['type' => $type, 'msg' => $msg, 'detail' => $detail];
}
function take_flash(): array { $f = $_SESSION['flash'] ?? []; unset($_SESSION['flash']); return $f; }

const RE_DOMAIN = '/^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$/';
const RE_HOST   = '/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/';
const RE_EMAIL  = '/^[a-z0-9._%+-]+@([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$/';

// --------------------------------------------------------------- database --
function db(): PDO {
    static $pdo = null;
    if ($pdo) return $pdo;
    $file = cfg('data_dir', '/var/lib/server-panel') . '/panel.sqlite';
    $pdo = new PDO('sqlite:' . $file, null, null, [
        PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
        PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
    ]);
    $pdo->exec('PRAGMA journal_mode=WAL');
    $pdo->exec('CREATE TABLE IF NOT EXISTS users (
        id INTEGER PRIMARY KEY, username TEXT UNIQUE NOT NULL, password TEXT NOT NULL,
        created TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, last_login TEXT)');
    $pdo->exec('CREATE TABLE IF NOT EXISTS audit (
        id INTEGER PRIMARY KEY, ts TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        username TEXT, ip TEXT, action TEXT, detail TEXT, ok INTEGER)');
    $pdo->exec('CREATE TABLE IF NOT EXISTS login_fail (ip TEXT, ts INTEGER)');
    if ((int)$pdo->query('PRAGMA user_version')->fetchColumn() < 4) db_upgrade($pdo);
    return $pdo;
}

/** Aggiornamento del database: 1 = due fattori e sessioni revocabili (0.11.0), 2 = gruppi (0.12.0),
 *  3 = cambio password (0.14.0), 4 = template delle app Docker (0.15.4) */
function db_upgrade(PDO $pdo): void {
    $pdo->exec('BEGIN IMMEDIATE');
    // Un'altra richiesta può averlo già fatto mentre questa aspettava
    if ((int)$pdo->query('PRAGMA user_version')->fetchColumn() < 1) {
        $pdo->exec('ALTER TABLE users ADD COLUMN mfa_secret TEXT');
        $pdo->exec('ALTER TABLE users ADD COLUMN mfa_since TEXT');
        $pdo->exec('ALTER TABLE users ADD COLUMN mfa_last_step INTEGER NOT NULL DEFAULT 0');
        $pdo->exec("ALTER TABLE users ADD COLUMN trusted_ips TEXT NOT NULL DEFAULT ''");
        $pdo->exec("ALTER TABLE users ADD COLUMN session_token TEXT NOT NULL DEFAULT ''");
        $pdo->exec('CREATE TABLE mfa_recovery (user_id INTEGER NOT NULL, hash TEXT NOT NULL)');
        $pdo->exec('CREATE TABLE mfa_fail (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL, ts INTEGER NOT NULL)');
        $pdo->exec('PRAGMA user_version=1');
    }
    if ((int)$pdo->query('PRAGMA user_version')->fetchColumn() < 2) {
        db_upgrade_perms($pdo);
        $pdo->exec('PRAGMA user_version=2');
    }
    if ((int)$pdo->query('PRAGMA user_version')->fetchColumn() < 3) {
        $pdo->exec('ALTER TABLE users ADD COLUMN password_changed TEXT');     // NULL = prima della 0.14.0
        $pdo->exec('ALTER TABLE users ADD COLUMN must_change INTEGER NOT NULL DEFAULT 0');
        $pdo->exec('PRAGMA user_version=3');
    }
    if ((int)$pdo->query('PRAGMA user_version')->fetchColumn() < 4) {
        $pdo->exec("CREATE TABLE docker_templates (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL, version INTEGER NOT NULL,
            description TEXT NOT NULL DEFAULT '', category TEXT NOT NULL DEFAULT '', compose TEXT NOT NULL, obsolete INTEGER NOT NULL DEFAULT 0,
            updated TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, updated_by TEXT NOT NULL DEFAULT '', UNIQUE (code, version))");
        $pdo->exec('PRAGMA user_version=4');
    }
    $pdo->exec('COMMIT');
}

/** Prima riga / primo valore, chiudendo subito la lettura (vedi try_login) */
function db_row(string $sql, array $args = []): ?array {
    $st = db()->prepare($sql); $st->execute($args);
    $row = $st->fetch(); $st->closeCursor();
    return $row ?: null;
}
function db_value(string $sql, array $args = []): mixed {
    $row = db_row($sql, $args);
    return $row ? reset($row) : null;
}

function audit(string $action, string $detail, bool $ok, ?string $who = null): void {
    db()->prepare('INSERT INTO audit (username, ip, action, detail, ok) VALUES (?,?,?,?,?)')
        ->execute([$who ?? current_user() ?? '-', client_ip(), $action, $detail, $ok ? 1 : 0]);
    // Ogni tanto tengo solo le ultime ~10000 righe: il registro non cresce all'infinito.
    if (random_int(1, 50) === 1) db()->exec('DELETE FROM audit WHERE id <= (SELECT MAX(id) FROM audit) - 10000');
}

/** Valore nonce per la Content-Security-Policy (uguale per tutta la richiesta). */
function csp_nonce(): string {
    static $n = null;
    if ($n === null) $n = base64_encode(random_bytes(16));
    return $n;
}

// ---------------------------------------------------------------- sessione --
function start_session(): void {
    session_name('SRVPANEL');
    // use_strict_mode: PHP rifiuta un id di sessione non generato da lui (niente
    // session fixation con un id scelto dall'attaccante).
    ini_set('session.use_strict_mode', '1');
    session_set_cookie_params(['lifetime' => 0, 'path' => '/', 'secure' => true,
                               'httponly' => true, 'samesite' => 'Strict']);
    session_start();
    $timeout = (int)cfg('session_timeout', 1800);
    if (isset($_SESSION['last']) && time() - $_SESSION['last'] > $timeout) {
        $_SESSION = [];
        session_regenerate_id(true);
        flash('warn', 'Sessione scaduta per inattività.');
    }
    $_SESSION['last'] = time();
    if (isset($_SESSION['user']) && ($why = session_problem()) !== null) {
        $_SESSION = ['last' => time()];
        session_regenerate_id(true);
        flash('warn', $why);
    }
}

/** Riga del database dell'utente collegato */
function current_row(): ?array {
    return isset($_SESSION['uid']) ? db_row('SELECT * FROM users WHERE id=?', [$_SESSION['uid']]) : null;
}

/**
 * A ogni pagina: l'utente esiste ancora e la sua sessione non è stata chiusa
 * (eliminazione, cambio password, azzeramento dell'app). Ritorna il motivo se non vale più.
 */
function session_problem(): ?string {
    $u = current_row();
    if (!$u || $u['username'] !== $_SESSION['user'] || $u['session_token'] === ''
        || !hash_equals($u['session_token'], (string)($_SESSION['token'] ?? ''))) return 'Sessione chiusa: accedi di nuovo.';
    if (!mfa_on()) return null;
    $how = $_SESSION['how'] ?? '';
    if ($how === 'off') return 'Autenticazione a due fattori attivata: accedi di nuovo.';
    if ($how === 'ip' && (($_SESSION['ip'] ?? '') !== client_ip() || !mfa_ip_trusted($u, client_ip()))) {
        return 'Il tuo indirizzo IP è cambiato o non è più tra quelli senza codice: accedi di nuovo.';
    }
    return null;
}

/** Chiude tutte le sessioni dell'utente, tranne quella in uso se è la sua */
function revoke_sessions(int $uid): void {
    db()->prepare('UPDATE users SET session_token=? WHERE id=?')->execute([bin2hex(random_bytes(16)), $uid]);
    keep_own_session($uid);
}
function keep_own_session(int $uid): void {
    if (($_SESSION['uid'] ?? null) === $uid) $_SESSION['token'] = db_value('SELECT session_token FROM users WHERE id=?', [$uid]);
}

/** Nuova password: salva data e ora, imposta o toglie l'obbligo di cambiarla e chiude le altre sessioni dell'utente */
function set_password(int $uid, string $new, bool $mustChange = false): void {
    db()->prepare('UPDATE users SET password=?, password_changed=CURRENT_TIMESTAMP, must_change=? WHERE id=?')
        ->execute([password_hash($new, PASSWORD_DEFAULT), $mustChange ? 1 : 0, $uid]);
    revoke_sessions($uid);
}
/** L'utente è entrato ma deve ancora scegliere una nuova password: fino ad allora può aprire solo quella pagina */
function password_pending(): bool {
    if (empty($_SESSION['must_change'])) return false;
    if ((int)(current_row()['must_change'] ?? 0) === 1) return true;
    unset($_SESSION['must_change']);      // l'obbligo è stato tolto nel frattempo
    return false;
}

function current_user(): ?string { return $_SESSION['user'] ?? null; }

function csrf_token(): string {
    if (empty($_SESSION['csrf'])) $_SESSION['csrf'] = bin2hex(random_bytes(32));
    return $_SESSION['csrf'];
}
function csrf_field(): string { return '<input type="hidden" name="_csrf" value="' . h(csrf_token()) . '">'; }
function csrf_check(): void {
    if (!hash_equals($_SESSION['csrf'] ?? '', (string)($_POST['_csrf'] ?? ''))) {
        http_response_code(400);
        exit('Richiesta non valida (token CSRF). Ricarica la pagina.');
    }
}

// ------------------------------------------------------------------ login --
const MAX_FAILS = 5;
const FAIL_WINDOW = 900;

function login_blocked(): bool {
    $st = db()->prepare('SELECT COUNT(*) FROM login_fail WHERE ip=? AND ts>?');
    $st->execute([client_ip(), time() - FAIL_WINDOW]);
    return (int)$st->fetchColumn() >= MAX_FAILS;
}

/**
 * Primo passaggio: utente e password. Ritorna:
 *   ok      accesso completato
 *   code    serve il codice dell'app
 *   enroll  va associata un'app
 *   fail    dati errati o troppi tentativi
 */
function try_login(string $user, string $pass): string {
    db()->prepare('DELETE FROM login_fail WHERE ts<?')->execute([time() - FAIL_WINDOW]);
    if (login_blocked()) return 'fail';
    // db_row chiude la lettura: se resta aperta, un altro accesso nello stesso
    // momento fa fallire le scritture qui sotto ("database is locked")
    $row = db_row('SELECT * FROM users WHERE username=?', [$user]);
    // Verifico sempre una password: con un hash fittizio se l'utente non esiste,
    // così il tempo di risposta non rivela quali nomi utente sono validi.
    $valid = $row && password_verify($pass, $row['password']);
    if (!$row) password_verify($pass, '$2y$10$k6wcwvDLiucYV0nYMBIHneisFPcXkOLgTKIXnMCOOQt7Z/1mfpVOy');
    if (!$valid) {
        login_fail();
        audit('login', $user, false);
        return 'fail';
    }
    if (password_needs_rehash($row['password'], PASSWORD_DEFAULT)) {
        db()->prepare('UPDATE users SET password=? WHERE id=?')->execute([password_hash($pass, PASSWORD_DEFAULT), $row['id']]);
    }
    if ($row['session_token'] === '') {
        db()->prepare("UPDATE users SET session_token=? WHERE id=? AND session_token=''")->execute([bin2hex(random_bytes(16)), $row['id']]);
        $row = db_row('SELECT * FROM users WHERE id=?', [$row['id']]);
    }
    if (!mfa_on()) { complete_login($row, 'off'); return 'ok'; }
    if ($row['mfa_secret'] !== null && mfa_ip_trusted($row, client_ip())) { complete_login($row, 'ip'); return 'ok'; }
    // Non è ancora entrato: current_user() resta vuoto finché non passa il secondo passaggio
    session_regenerate_id(true);
    $_SESSION['pending'] = ['uid' => (int)$row['id'], 'token' => $row['session_token'], 'ts' => time()];
    unset($_SESSION['enroll']);
    return $row['mfa_secret'] !== null ? 'code' : 'enroll';
}

/** false se è l'ultimo amministratore: in quel caso non elimina nulla */
function delete_user(string $username): bool {
    $id = db_value('SELECT id FROM users WHERE username=?', [$username]);
    if ($id === null) return true;
    // Anche i dati collegati: SQLite può riassegnare lo stesso id a un utente nuovo
    return keep_one_admin(function () use ($id) {
        foreach (['mfa_recovery WHERE user_id', 'mfa_fail WHERE user_id', 'group_members WHERE user_id', 'user_perms WHERE user_id',
            'users WHERE id'] as $t) db()->prepare("DELETE FROM $t=?")->execute([$id]);
    });
}

function login_fail(): void {
    db()->prepare('INSERT INTO login_fail (ip, ts) VALUES (?,?)')->execute([client_ip(), time()]);
}

/** Utente che ha superato la password e deve ancora completare l'accesso */
function pending_user(): ?array {
    $p = $_SESSION['pending'] ?? null;
    if (!$p) return null;
    $u = db_row('SELECT * FROM users WHERE id=?', [$p['uid']]);
    $max = $u && $u['mfa_secret'] === null ? MFA_ENROLL_TIME : MFA_LOGIN_TIME;
    if (!$u || !mfa_on() || !hash_equals($u['session_token'], $p['token']) || time() - $p['ts'] > $max) {
        unset($_SESSION['pending'], $_SESSION['enroll']);
        return null;
    }
    return $u;
}

/** $how: code (codice o associazione), recovery, ip (senza codice da IP indicato), off (MFA spenta) */
function complete_login(array $row, string $how): void {
    session_regenerate_id(true);
    unset($_SESSION['pending'], $_SESSION['enroll']);
    $_SESSION['user'] = $row['username'];
    $_SESSION['uid'] = (int)$row['id'];
    $_SESSION['token'] = db_value('SELECT session_token FROM users WHERE id=?', [$row['id']]);
    $_SESSION['how'] = $how;
    $_SESSION['must_change'] = (int)$row['must_change'] === 1;
    $_SESSION['ip'] = client_ip();
    db()->prepare('UPDATE users SET last_login=CURRENT_TIMESTAMP WHERE id=?')->execute([$row['id']]);
    audit('login', $row['username'] . ['code' => '', 'recovery' => ' (codice di recupero)',
        'ip' => ' (senza codice, IP indicato)', 'off' => ' (MFA spenta)'][$how], true);
}

// ------------------------------------------------- comandi privilegiati ----
/**
 * Esegue il programma helper come root via sudo.
 * Ritorna ['ok'=>bool, 'code'=>int, 'out'=>string, 'err'=>string].
 */
function helper(array $args, ?string $stdin = null): array {
    $cmd = array_merge(['sudo', '-n', cfg('helper', '/usr/local/sbin/server-panel-helper')], array_map('strval', $args));
    $p = proc_open($cmd, [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
    if (!is_resource($p)) return ['ok' => false, 'code' => -1, 'out' => '', 'err' => 'Impossibile avviare il comando'];
    // Leggo stdout e stderr insieme mentre scrivo stdin: se leggessi prima tutto
    // stdout, un comando che riempie il buffer di stderr (o che legge stdin a blocchi)
    // si bloccherebbe e bloccherebbe anche il pannello (stallo dei pipe).
    $in = $pipes[0]; $so = $pipes[1]; $se = $pipes[2];
    foreach ([$in, $so, $se] as $s) stream_set_blocking($s, false);
    $out = ''; $err = ''; $pos = 0; $len = $stdin === null ? 0 : strlen($stdin);
    if ($len === 0) { fclose($in); $in = null; }
    while ($so !== null || $se !== null || $in !== null) {
        $r = []; if ($so !== null) $r[] = $so; if ($se !== null) $r[] = $se;
        $w = $in !== null ? [$in] : []; $e = null;
        if (!$r && !$w) break;
        if (@stream_select($r, $w, $e, 10) === false) break;
        foreach ($r as $pipe) {
            $buf = fread($pipe, 65536);
            if ($buf !== false && $buf !== '') { if ($pipe === $so) $out .= $buf; else $err .= $buf; }
            if (($buf === '' || $buf === false) && feof($pipe)) {
                if ($pipe === $so) { fclose($so); $so = null; } else { fclose($se); $se = null; }
            }
        }
        if ($w) {
            $n = fwrite($in, substr($stdin, $pos, 1048576));
            if ($n === false || $n === 0) { fclose($in); $in = null; }
            else { $pos += $n; if ($pos >= $len) { fclose($in); $in = null; } }
        }
    }
    if ($in !== null) fclose($in);
    if ($so !== null) fclose($so);
    if ($se !== null) fclose($se);
    $code = proc_close($p);
    $strip = fn($s) => preg_replace('/\e\[[0-9;]*m/', '', (string)$s);
    return ['ok' => $code === 0, 'code' => $code, 'out' => $strip($out), 'err' => $strip($err)];
}

/**
 * Come helper(), ma per i dati grandi: non tiene nulla in memoria.
 * $head viene scritto su stdin. Ritorna il processo con la prima riga di output già letta; il resto si invia
 * al browser con helper_stream_send(). Se 'ok' è false il processo è già chiuso.
 */
function helper_stream(array $args, string $head): array {
    $errf = tmpfile();
    $cmd = array_merge(['sudo', '-n', cfg('helper', '/usr/local/sbin/server-panel-helper')], array_map('strval', $args));
    $p = proc_open($cmd, [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => $errf], $pipes);
    if (!is_resource($p)) return ['ok' => false, 'first' => '', 'err' => 'Impossibile avviare il comando'];
    @fwrite($pipes[0], $head); fclose($pipes[0]);
    $first = fgets($pipes[1]);
    if ($first === false) {
        fclose($pipes[1]); proc_close($p); rewind($errf);
        return ['ok' => false, 'first' => '', 'err' => preg_replace('/\e\[[0-9;]*m/', '', (string)stream_get_contents($errf))];
    }
    return ['ok' => true, 'first' => rtrim($first, "\n"), 'err' => '', 'proc' => $p, 'out' => $pipes[1], 'errf' => $errf];
}

/** Invia al browser l'output di helper_stream(); true se il comando è finito bene. */
function helper_stream_send(array $s): bool {
    session_write_close();   // altrimenti le altre pagine aspettano la fine del download
    while (ob_get_level() > 0) ob_end_clean();
    while (!feof($s['out'])) {
        $buf = fread($s['out'], 262144);
        if ($buf === false) break;
        echo $buf; flush();
    }
    fclose($s['out']);
    return proc_close($s['proc']) === 0;
}

/** helper() con i dati di stdin presi da un file, dopo la riga $head. */
function helper_file(array $args, string $head, string $file): array {
    $cmd = array_merge(['sudo', '-n', cfg('helper', '/usr/local/sbin/server-panel-helper')], array_map('strval', $args));
    $errf = tmpfile(); $outf = tmpfile();
    $in = fopen($file, 'rb');
    $p = $in ? proc_open($cmd, [0 => ['pipe', 'r'], 1 => $outf, 2 => $errf], $pipes) : false;
    if (!is_resource($p)) return ['ok' => false, 'code' => -1, 'out' => '', 'err' => 'Impossibile avviare il comando'];
    @fwrite($pipes[0], $head); @stream_copy_to_stream($in, $pipes[0]); fclose($pipes[0]);
    $code = proc_close($p);
    rewind($outf); rewind($errf);
    return ['ok' => $code === 0, 'code' => $code, 'out' => (string)stream_get_contents($outf),
            'err' => preg_replace('/\e\[[0-9;]*m/', '', (string)stream_get_contents($errf))];
}

/** Esegue un'azione che modifica il sistema: registra nel log e mostra l'esito. */
function run_action(string $label, array $args, ?string $stdin = null): bool {
    $r = helper($args, $stdin);
    audit($args[0] . (isset($args[1]) && !str_starts_with((string)$args[1], '-') ? ' ' . $args[1] : ''),
          implode(' ', array_slice($args, 1)), $r['ok']);
    $detail = trim($r['out'] . "\n" . $r['err']);
    flash($r['ok'] ? 'ok' : 'error', $label . ($r['ok'] ? ': completato.' : ': non riuscito.'), $detail);
    return $r['ok'];
}

/** Righe TSV prodotte dall'helper, già divise in colonne. */
function helper_rows(array $args): array {
    $r = helper($args);
    if (!$r['ok']) return [];
    $rows = [];
    foreach (preg_split('/\R/', trim($r['out'])) as $line) {
        if ($line !== '') $rows[] = explode("\t", $line);
    }
    return $rows;
}

function server_info(): array {
    static $info = null;
    if ($info !== null) return $info;
    $info = [];
    foreach (preg_split('/\R/', helper(['info'])['out']) as $l) {
        if (str_contains($l, '=')) { [$k, $v] = explode('=', $l, 2); $info[$k] = $v; }
    }
    return $info;
}

// ------------------------------------------------------- moduli e router ----
/**
 * Ogni modulo è una cartella in modules/ con un file module.php che ritorna:
 *   ['id'=>..., 'title'=>..., 'order'=>int, 'menu'=>bool|callable,
 *    'enabled'=>callable|null, 'routes'=>['GET /percorso'=>callable, ...],
 *    'access'=>['GET /percorso'=>autorizzazione, ...]]   (vedi app/perms.php)
 */
function load_modules(): array {
    $mods = [];
    foreach (glob(PANEL_ROOT . '/modules/*/module.php') as $f) {
        $m = require $f;
        // enabled() interroga l'helper (server_info): lo valuto solo quando c'è un
        // utente collegato. Prima del login servono solo le pagine di accesso, così
        // una richiesta non autenticata non fa partire sudo a ogni colpo.
        if (isset($m['enabled']) && is_callable($m['enabled']) && current_user() !== null && !$m['enabled']()) continue;
        $mods[$m['id']] = $m + ['order' => 50, 'menu' => true];
    }
    uasort($mods, fn($a, $b) => $a['order'] <=> $b['order']);
    return $mods;
}

function dispatch(array $modules): void {
    $path = rtrim(parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/', '/') ?: '/';
    $key = ($_SERVER['REQUEST_METHOD'] ?? 'GET') . ' ' . $path;
    foreach ($modules as $m) {
        if (isset($m['routes'][$key])) {
            // Password da cambiare: prima di quella pagina si vedono solo i codici di recupero appena creati
            if (current_user() !== null && password_pending() && !in_array($key, ['GET /login/password', 'POST /login/password', 'POST /logout'], true)
                && !($key === 'GET /users/recovery' && isset($_SESSION['recovery_show']))) redirect('/login/password');
            // Unico controllo dei diritti: vale per tutte le pagine e le azioni
            if (!can_route($key)) {
                if ($key === 'GET /') redirect(home_url());
                deny();
            }
            if (str_starts_with($key, 'POST ')) csrf_check();
            // 'parent': le pagine sotto il percorso del modulo stanno in una scheda di un'altra voce del menu
            $GLOBALS['active_module'] = isset($m['parent']) && str_starts_with($path, $m['path']) ? $m['parent'] : $m['id'];
            ($m['routes'][$key])();
            return;
        }
    }
    http_response_code(404);
    page('Pagina non trovata', '<p>La pagina richiesta non esiste.</p>');
}
