<?php
/**
 * Server Panel - autenticazione a due fattori: codici TOTP (RFC 6238), chiavi
 * cifrate nel database, codici di recupero, IP da cui il codice non serve.
 */
declare(strict_types=1);

const MFA_PERIOD = 30;          // secondi di validità di un codice (valore usato da tutte le app)
const MFA_RECOVERY_CODES = 10;
const MFA_MAX_FAILS = 5;        // codici errati per utente in FAIL_WINDOW secondi
const MFA_LOGIN_TIME = 300;     // secondi per inserire il codice dopo la password
const MFA_ENROLL_TIME = 900;    // secondi per completare l'associazione
const MFA_MAX_IPS = 20;
const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/** PANEL_MFA="no" in server.conf la spegne per tutti */
function mfa_on(): bool { return (bool)cfg('mfa', true); }

// ------------------------------------------------------------- cifratura ----
/** Chiave di cifratura creata da install-panel.sh; null se manca o non è valida */
function mfa_key(): ?string {
    static $k = false;
    if ($k === false) {
        $raw = base64_decode(trim((string)@file_get_contents((string)cfg('mfa_key_file', '/etc/server-setup/panel-mfa.key'))), true);
        $k = is_string($raw) && strlen($raw) === 32 ? $raw : null;
    }
    return $k;
}

function mfa_encrypt(string $secret, int $uid): string {
    $key = mfa_key() ?? throw new RuntimeException('Chiave di cifratura MFA mancante');
    $iv = random_bytes(12); $tag = '';
    $c = openssl_encrypt($secret, 'aes-256-gcm', $key, OPENSSL_RAW_DATA, $iv, $tag, "user:$uid");
    if ($c === false) throw new RuntimeException('Cifratura MFA non riuscita');
    return base64_encode($iv . $tag . $c);
}

function mfa_decrypt(string $data, int $uid): ?string {
    $raw = base64_decode($data, true); $key = mfa_key();
    if ($key === null || !is_string($raw) || strlen($raw) < 29) return null;
    $s = openssl_decrypt(substr($raw, 28), 'aes-256-gcm', $key, OPENSSL_RAW_DATA, substr($raw, 0, 12), substr($raw, 12, 16), "user:$uid");
    return $s === false ? null : $s;
}

// ------------------------------------------------------------------ TOTP ----
function base32_encode(string $bin): string {
    $bits = ''; $out = '';
    foreach (str_split($bin) as $c) $bits .= str_pad(decbin(ord($c)), 8, '0', STR_PAD_LEFT);
    foreach (str_split($bits, 5) as $b) $out .= B32[bindec(str_pad($b, 5, '0'))];
    return $out;
}

function totp(string $secret, int $step, int $digits = 6): string {
    $h = hash_hmac('sha1', pack('J', $step), $secret, true);
    $n = unpack('N', substr($h, ord($h[19]) & 15, 4))[1] & 0x7fffffff;
    return str_pad((string)($n % 10 ** $digits), $digits, '0', STR_PAD_LEFT);
}

/** Intervallo a cui appartiene il codice (precedente, attuale o successivo); null se errato */
function totp_step(string $secret, string $code): ?int {
    $now = intdiv(time(), MFA_PERIOD); $found = null;
    foreach ([$now - 1, $now, $now + 1] as $s) if (hash_equals(totp($secret, $s), $code)) $found = $s;
    return $found;
}

/** Il nome comprende il server: Microsoft Authenticator sovrascrive gli account con lo stesso nome */
function mfa_uri(string $secret, string $user): string {
    $host = rawurlencode((string)gethostname());
    return "otpauth://totp/$host:" . rawurlencode($user) . '?secret=' . base32_encode($secret) . "&issuer=$host";
}

/**
 * Immagine PNG del QR (null se qrencode manca o fallisce); la chiave passa via stdin, mai
 * come argomento. open_basedir vieta al pannello di aprire /usr/bin e /dev: per questo non
 * si controlla prima se il programma esiste e si usa 'null' invece del file /dev/null.
 */
function mfa_qr_png(string $uri): ?string {
    $p = @proc_open(['/usr/bin/qrencode', '-t', 'PNG', '-s', '6', '-m', '4', '-o', '-'],
                    [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['null']], $pipes);
    if (!is_resource($p)) return null;
    fwrite($pipes[0], $uri); fclose($pipes[0]);
    $png = stream_get_contents($pipes[1]); fclose($pipes[1]);
    return proc_close($p) === 0 && $png !== '' ? $png : null;
}

// ---------------------------------------------------- verifica dei codici ----
/**
 * Controlla il codice dell'app o un codice di recupero.
 * Ritorna ok | recovery | bad | used (già usato) | blocked | nokey.
 */
function mfa_check(array $u, string $input): string {
    $uid = (int)$u['id']; $db = db();
    // Il tentativo si registra prima della verifica: molte richieste nello stesso
    // istante non possono superare il limite
    $db->prepare('DELETE FROM mfa_fail WHERE ts<?')->execute([time() - FAIL_WINDOW]);
    $db->prepare('INSERT INTO mfa_fail (user_id, ts) VALUES (?,?)')->execute([$uid, time()]);
    $try = (int)$db->lastInsertId();
    if ((int)db_value('SELECT COUNT(*) FROM mfa_fail WHERE user_id=? AND id<=?', [$uid, $try]) > MFA_MAX_FAILS) {
        $db->prepare('DELETE FROM mfa_fail WHERE id=?')->execute([$try]);
        return 'blocked';
    }
    $res = mfa_match($u, $input);
    if ($res === 'ok' || $res === 'recovery') $db->prepare('DELETE FROM mfa_fail WHERE user_id=?')->execute([$uid]);
    return $res;
}

function mfa_match(array $u, string $input): string {
    $uid = (int)$u['id'];
    if (mfa_key() === null) return 'nokey';
    $code = preg_replace('/\s+/', '', $input);
    if (preg_match('/^\d{6}$/', $code)) {
        $secret = mfa_decrypt((string)$u['mfa_secret'], $uid);
        if ($secret === null) return 'nokey';
        $step = totp_step($secret, $code);
        if ($step === null) return 'bad';
        // Ogni codice vale una volta sola, anche con due invii insieme
        $st = db()->prepare('UPDATE users SET mfa_last_step=? WHERE id=? AND mfa_last_step<? AND mfa_secret=?');
        $st->execute([$step, $uid, $step, $u['mfa_secret']]);
        return $st->rowCount() === 1 ? 'ok' : 'used';
    }
    $st = db()->prepare('DELETE FROM mfa_recovery WHERE user_id=? AND hash=?');
    $st->execute([$uid, recovery_hash($uid, $input)]);
    return $st->rowCount() === 1 ? 'recovery' : 'bad';
}

function mfa_error(string $res): string {
    return match ($res) {
        'used'    => 'Codice già usato: aspetta che l\'app mostri il successivo.',
        'blocked' => 'Troppi codici errati per questo utente: riprova tra 15 minuti.',
        'nokey'   => 'Il codice non si può verificare: la chiave di cifratura del server manca o è cambiata. Dalla console: panel-admin.sh mfa-reset <utente>',
        default   => 'Codice errato. Se è giusto nell\'app, controlla che l\'ora del telefono e del server coincidano.',
    };
}

// -------------------------------------------------- associazione e reset ----
function recovery_hash(int $uid, string $code): string {
    // I codici sono casuali (50 bit): basta un hash con la chiave del server
    return hash_hmac('sha256', $uid . ':' . preg_replace('/[^A-Z2-7]/', '', strtoupper($code)), (string)mfa_key());
}

/** Sostituisce i codici di recupero e ritorna quelli nuovi, in chiaro */
function mfa_new_recovery(int $uid): array {
    $codes = [];
    db()->prepare('DELETE FROM mfa_recovery WHERE user_id=?')->execute([$uid]);
    $ins = db()->prepare('INSERT INTO mfa_recovery (user_id, hash) VALUES (?,?)');
    for ($i = 0; $i < MFA_RECOVERY_CODES; $i++) {
        $c = '';
        for ($j = 0; $j < 10; $j++) $c .= B32[random_int(0, 31)];
        $c = substr($c, 0, 5) . '-' . substr($c, 5);
        $ins->execute([$uid, recovery_hash($uid, $c)]);
        $codes[] = $c;
    }
    return $codes;
}

function mfa_recovery_left(int $uid): int {
    return (int)db_value('SELECT COUNT(*) FROM mfa_recovery WHERE user_id=?', [$uid]);
}

/**
 * Salva l'app associata. Con $onlyNew non sostituisce un'app già presente.
 * Ritorna i codici di recupero, oppure null se non ha salvato nulla.
 */
function mfa_enroll(int $uid, string $secret, int $step, bool $onlyNew): ?array {
    $db = db();
    $db->exec('BEGIN IMMEDIATE');
    try {
        $st = $db->prepare('UPDATE users SET mfa_secret=?, mfa_since=CURRENT_TIMESTAMP, mfa_last_step=?, session_token=? WHERE id=?'
            . ($onlyNew ? ' AND mfa_secret IS NULL' : ''));
        $st->execute([mfa_encrypt($secret, $uid), $step, bin2hex(random_bytes(16)), $uid]);
        $codes = $st->rowCount() === 1 ? mfa_new_recovery($uid) : null;
        $db->exec('COMMIT');
        return $codes;
    } catch (Throwable $e) {
        $db->exec('ROLLBACK');
        throw $e;
    }
}

/** Toglie app e codici di recupero e chiude le sessioni aperte dell'utente */
function mfa_reset(int $uid, bool $clearIps = false): void {
    db()->prepare('UPDATE users SET mfa_secret=NULL, mfa_since=NULL, mfa_last_step=0, session_token=?'
        . ($clearIps ? ", trusted_ips=''" : '') . ' WHERE id=?')->execute([bin2hex(random_bytes(16)), $uid]);
    db()->prepare('DELETE FROM mfa_recovery WHERE user_id=?')->execute([$uid]);
    db()->prepare('DELETE FROM mfa_fail WHERE user_id=?')->execute([$uid]);
}

// --------------------------------------------------- IP senza codice --------
/** "192.168.1.10/24" -> "192.168.1.0/24"; null se non valido */
function net_normalize(string $s): ?string {
    if (!preg_match('#^([0-9a-fA-F:.]+)(?:/(\d{1,3}))?$#', $s, $m)) return null;
    $ip = @inet_pton($m[1]);
    if ($ip === false) return null;
    $max = strlen($ip) * 8; $bits = isset($m[2]) ? (int)$m[2] : $max;
    if ($bits > $max) return null;
    for ($i = 0; $i < strlen($ip); $i++) {
        $keep = max(0, min(8, $bits - $i * 8));
        $ip[$i] = chr(ord($ip[$i]) & (0xff << (8 - $keep)) & 0xff);
    }
    return inet_ntop($ip) . ($bits === $max ? '' : "/$bits");
}

function net_bits(string $net): int {
    $p = explode('/', $net);
    return isset($p[1]) ? (int)$p[1] : (str_contains($net, ':') ? 128 : 32);
}

/** Vero se $inner (IP o rete) è tutto dentro la rete $outer */
function net_contains(string $outer, string $inner): bool {
    $o = net_normalize($outer); $i = net_normalize($inner);
    if ($o === null || $i === null || str_contains($o, ':') !== str_contains($i, ':')) return false;
    $b = net_bits($o);
    return net_bits($i) >= $b && net_normalize(explode('/', $i)[0] . "/$b") === net_normalize(explode('/', $o)[0] . "/$b");
}

/** Gli indirizzi del server non valgono mai: dietro un proxy locale tutti arriverebbero da lì */
function ip_is_server(string $ip): bool {
    if (net_contains('127.0.0.0/8', $ip) || net_contains('::1', $ip) || $ip === ($_SERVER['SERVER_ADDR'] ?? '')) return true;
    foreach (net_get_interfaces() ?: [] as $if) {
        foreach ($if['unicast'] ?? [] as $a) {
            if (isset($a['address']) && net_normalize($a['address']) === net_normalize($ip)) return true;
        }
    }
    return false;
}

function mfa_ip_trusted(array $u, string $ip): bool {
    $list = preg_split('/\s+/', (string)$u['trusted_ips'], -1, PREG_SPLIT_NO_EMPTY);
    if (!$list || ip_is_server($ip)) return false;
    foreach ($list as $n) if (net_contains($n, $ip)) return true;
    return false;
}

/** Controlla l'elenco scritto dall'utente. Ritorna [reti, errori, avvisi]. */
function mfa_parse_ips(string $text): array {
    $nets = []; $err = []; $warn = [];
    foreach (preg_split('/[\s,;]+/', $text, -1, PREG_SPLIT_NO_EMPTY) as $s) {
        $n = net_normalize($s);
        if ($n === null) { $err[] = "$s: non è un IP o una rete valida"; continue; }
        if (net_bits($n) === 0) { $err[] = "$s: comprende qualsiasi indirizzo"; continue; }
        if (net_bits($n) < (str_contains($n, ':') ? 64 : 24)) $warn[] = "$n è una rete molto ampia";
        if (!str_contains($n, '/') && ip_is_server($n)) $warn[] = "$n è un indirizzo del server: il codice verrà chiesto comunque";
        $nets[$n] = $n;
    }
    if (count($nets) > MFA_MAX_IPS) $err[] = 'al massimo ' . MFA_MAX_IPS . ' indirizzi o reti';
    $allowed = preg_split('/\s+/', (string)cfg('allowed_ips', ''), -1, PREG_SPLIT_NO_EMPTY);
    $covers = fn($a) => (bool)array_filter($nets, fn($n) => net_contains($n, $a));
    // 127.0.0.1 è tra le reti ammesse predefinite, ma non riguarda i computer degli utenti
    $allowed = array_filter($allowed, fn($a) => !net_contains('127.0.0.0/8', $a));
    if ($nets && $allowed && !array_filter($allowed, fn($a) => !$covers($a))) {
        $warn[] = 'l\'elenco copre tutte le reti da cui si raggiunge il pannello: a questo utente il codice non verrà mai chiesto';
    }
    return [array_values($nets), $err, $warn];
}
