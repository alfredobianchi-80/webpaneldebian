<?php
/**
 * Server Panel - autorizzazioni, gruppi e controllo degli accessi
 *
 * Ogni modulo dichiara in 'access' l'autorizzazione richiesta da ogni pagina e azione:
 *   'GET /dns' => 'dns.view'                              serve questa autorizzazione
 *   'GET /' => ['dashboard.view', 'services.control']     ne basta una
 *   ... => 'self'      qualsiasi utente collegato     ... => 'public'   anche prima del login
 * Ciò che non è dichiarato è riservato agli amministratori (autorizzazione '*').
 *
 * Per aggiungere un'autorizzazione assegnabile: una riga in PERMS e il suo nome nelle
 * voci 'access' che deve permettere. Il database non cambia.
 */
declare(strict_types=1);

/**
 * Autorizzazioni che si possono assegnare a gruppi e utenti: nome => [titolo, descrizione].
 * '*.view' vale per tutte quelle che finiscono con .view, anche di moduli futuri.
 * Equivalgono al controllo completo del server, quindi da non aggiungere qui:
 * docker.manage, docker.compose, files.manage, system.manage, users.manage.
 */
const PERMS = [
    'services.control' => ['Gestire i servizi', 'avviare, fermare, riavviare e ricaricare i servizi dalla pagina Stato'],
    'ftp.temp'         => ['Creare account FTP temporanei', 'solo account liberi con scadenza vicina, in una sottocartella dello spazio FTP; vede solo i propri'],
    'mail.autoreply'   => ['Gestire i risponditori', 'periodi e testi delle risposte automatiche di tutte le caselle di posta'],
    '*.view'           => ['Vedere tutte le pagine', 'sola lettura; senza password, file compose, contenuto dei file, certificati, utenti e registro'],
];
const ADMIN_GROUP = 'Amministratori';

/** 0.12.0: gruppi e autorizzazioni. Chi esiste già resta amministratore. */
function db_upgrade_perms(PDO $pdo): void {
    $pdo->exec('CREATE TABLE panel_groups (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL COLLATE NOCASE,
        description TEXT NOT NULL DEFAULT \'\', builtin INTEGER NOT NULL DEFAULT 0)');
    $pdo->exec('CREATE TABLE group_perms (group_id INTEGER NOT NULL, perm TEXT NOT NULL, PRIMARY KEY (group_id, perm))');
    $pdo->exec('CREATE TABLE group_members (group_id INTEGER NOT NULL, user_id INTEGER NOT NULL, PRIMARY KEY (group_id, user_id))');
    $pdo->exec('CREATE TABLE user_perms (user_id INTEGER NOT NULL, perm TEXT NOT NULL, PRIMARY KEY (user_id, perm))');
    $pdo->exec("INSERT INTO panel_groups (id, name, description, builtin) VALUES
        (1, '" . ADMIN_GROUP . "', 'Controllo completo del server', 1), (2, 'Sola lettura', 'Vede tutte le pagine senza modificare nulla', 0)");
    $pdo->exec("INSERT INTO group_perms (group_id, perm) VALUES (1, '*'), (2, '*.view')");
    $pdo->exec('INSERT INTO group_members (group_id, user_id) SELECT 1, id FROM users');
}
function admin_group_id(): int { return (int)db_value('SELECT id FROM panel_groups WHERE builtin=1'); }

// ------------------------------------------------------------ controllo ----
/** Autorizzazioni di un utente: nome => [da dove arrivano]. Rilette a ogni pagina. */
function perms_of(int $uid): array {
    $out = [];
    $st = db()->prepare('SELECT p.perm, g.name AS src FROM group_members m JOIN panel_groups g ON g.id=m.group_id
        JOIN group_perms p ON p.group_id=g.id WHERE m.user_id=?
        UNION ALL SELECT perm, \'\' FROM user_perms WHERE user_id=?');
    $st->execute([$uid, $uid]);
    foreach ($st->fetchAll() as $r) {
        // Un nome non più in elenco (versione diversa) non dà diritti; '*' solo tramite gruppo
        if (isset(PERMS[$r['perm']]) || ($r['perm'] === '*' && $r['src'] !== '')) $out[$r['perm']][] = $r['src'];
    }
    return $out;
}
function is_admin(int $uid): bool { return isset(perms_of($uid)['*']); }
function my_perms(): array {
    static $cache = [];
    $uid = (int)($_SESSION['uid'] ?? 0);
    if (!$uid || current_user() === null) return [];
    return $cache[$uid] ??= perms_of($uid);
}
/** L'utente collegato ha l'autorizzazione? */
function can(string $perm): bool {
    $p = my_perms();
    return isset($p['*']) || isset($p[$perm]) || (str_ends_with($perm, '.view') && isset($p['*.view']));
}
/** Autorizzazione dichiarata per una voce ('GET /dns'); null = non dichiarata */
function route_access(string $key): array|string|null {
    foreach ($GLOBALS['modules'] ?? [] as $m) if (isset($m['routes'][$key])) return $m['access'][$key] ?? null;
    return null;
}
function can_route(string $key): bool {
    $need = route_access($key);
    if ($need === 'public') return true;
    if (current_user() === null) return false;
    if ($need === 'self' || can('*')) return true;
    foreach ((array)$need as $p) if (can($p)) return true;
    return false;
}
/** Azione (POST) permessa? Serve a mostrare moduli e pulsanti; il controllo vero è in dispatch() */
function can_do(string $action): bool { return can_route('POST ' . parse_url($action, PHP_URL_PATH)); }
/** $html solo se l'utente può eseguire l'azione */
function only(string $action, string $html): string { return can_do($action) ? $html : ''; }
/** Collegamento solo se la pagina è permessa, altrimenti il testo semplice (già HTML) o $else */
function link_if(string $href, string $label, string $class = '', ?string $else = null): string {
    if (!can_route('GET ' . parse_url($href, PHP_URL_PATH))) return $else ?? $label;
    return '<a href="' . h($href) . '"' . ($class !== '' ? ' class="' . h($class) . '"' : '') . '>' . $label . '</a>';
}

/** Prima pagina che l'utente può aprire */
function home_url(): string {
    foreach ($GLOBALS['modules'] as $m) if (in_menu($m)) return $m['path'];
    return '/profile';
}
function in_menu(array $m): bool {
    $show = is_callable($m['menu']) ? $m['menu']() : $m['menu'];
    return $show && can_route('GET ' . ($m['path'] ?? '/' . $m['id']));
}
function deny(): never {
    audit('accesso negato', ($_SERVER['REQUEST_METHOD'] ?? 'GET') . ' ' . substr((string)parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH), 0, 200), false);
    http_response_code(403);
    page('Non hai l\'autorizzazione', '<section class="card narrow"><p>Il tuo utente non può aprire questa pagina o eseguire questa operazione.
Se ti serve, chiedi a un amministratore del pannello.</p><p><a class="btn" href="' . h(home_url()) . '">Torna al pannello</a></p></section>');
    exit;
}

// ------------------------------------------------------------- modifica ----
function admin_count(): int {
    return (int)db_value("SELECT COUNT(DISTINCT m.user_id) FROM group_members m JOIN group_perms p ON p.group_id=m.group_id AND p.perm='*'");
}
/** Esegue $fn in una transazione; annulla tutto se alla fine non resta nessun amministratore */
function keep_one_admin(callable $fn): bool {
    db()->exec('BEGIN IMMEDIATE');
    try {
        $fn();
        $ok = admin_count() > 0;
        db()->exec($ok ? 'COMMIT' : 'ROLLBACK');
        return $ok;
    } catch (Throwable $e) {
        db()->exec('ROLLBACK');
        throw $e;
    }
}
/** Sostituisce gruppi e autorizzazioni dirette di un utente; false se era l'ultimo amministratore */
function set_user_rights(int $uid, array $groups, array $perms): bool {
    return keep_one_admin(function () use ($uid, $groups, $perms) {
        foreach (['group_members', 'user_perms'] as $t) db()->prepare("DELETE FROM $t WHERE user_id=?")->execute([$uid]);
        $g = db()->prepare('INSERT OR IGNORE INTO group_members (group_id, user_id) SELECT id, ? FROM panel_groups WHERE id=?');
        foreach ($groups as $id) $g->execute([$uid, (int)$id]);
        $p = db()->prepare('INSERT OR IGNORE INTO user_perms (user_id, perm) VALUES (?,?)');
        foreach ($perms as $x) if (isset(PERMS[$x])) $p->execute([$uid, $x]);
    });
}
function add_admin(int $uid): void {
    db()->prepare('INSERT OR IGNORE INTO group_members (group_id, user_id) VALUES (?,?)')->execute([admin_group_id(), $uid]);
}
/** Utenti che non sono amministratori */
function limited_users(): array {
    return array_values(array_filter(db()->query('SELECT id, username FROM users ORDER BY username')->fetchAll(), fn($u) => !is_admin((int)$u['id'])));
}
/** Descrizione breve dei diritti, per elenchi e registro */
function rights_label(int $uid): string {
    $g = db()->prepare('SELECT g.name FROM group_members m JOIN panel_groups g ON g.id=m.group_id WHERE m.user_id=? ORDER BY g.builtin DESC, g.name');
    $g->execute([$uid]);
    $l = $g->fetchAll(PDO::FETCH_COLUMN);
    $p = db()->prepare('SELECT perm FROM user_perms WHERE user_id=?'); $p->execute([$uid]);
    foreach ($p->fetchAll(PDO::FETCH_COLUMN) as $x) if (isset(PERMS[$x])) $l[] = PERMS[$x][0];
    return $l ? implode(', ', $l) : 'nessun diritto';
}
