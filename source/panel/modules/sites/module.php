<?php
/** Modulo: siti web (Apache + PHP-FPM) */
declare(strict_types=1);

/** Legge i dati di tutti i siti da /etc/server-setup/sites/*.conf */
function sites_all(): array {
    $sites = [];
    foreach (glob(cfg('sites_meta_dir', '/etc/server-setup/sites') . '/*.conf') as $f) {
        $s = sites_parse($f);
        if (!empty($s['FQDN'])) $sites[$s['FQDN']] = $s;
    }
    ksort($sites);
    return $sites;
}

function sites_parse(string $file): array {
    $d = [];
    foreach (file($file, FILE_IGNORE_NEW_LINES) ?: [] as $l) {
        if (preg_match('/^([A-Z_]+)="(.*)"$/', $l, $m)) $d[$m[1]] = $m[2];
    }
    return $d;
}

/** Sito indicato da ?fqdn= o dal campo POST fqdn; se non esiste torna all'elenco */
function sites_current(): array {
    $fqdn = strtolower($_POST['fqdn'] ?? $_GET['fqdn'] ?? '');
    $file = cfg('sites_meta_dir', '/etc/server-setup/sites') . '/' . $fqdn . '.conf';
    if (!preg_match(RE_DOMAIN, $fqdn) || !is_file($file)) {
        flash('error', 'Sito non trovato.');
        redirect('/sites');
    }
    return sites_parse($file);
}

function sites_php_options(string $selected, bool $withNone = true, string $default = ''): string {
    $html = '';
    foreach (array_filter(explode(' ', server_info()['php_versions'] ?? '')) as $v) {
        $html .= '<option value="' . h($v) . '"' . ($v === $selected ? ' selected' : '') . ($v === $default ? ' data-default' : '')
            . '>PHP ' . h($v) . '</option>';
    }
    if ($withNone) $html .= '<option value="no"' . ($selected === 'no' ? ' selected' : '') . '>Nessuno (sito statico)</option>';
    return $html;
}

/** Tipi di sito, nell'ordine dell'elenco (KIND nei dati del sito) */
const SITES_KINDS = ['web' => 'Sito WEB', 'port' => 'Inoltro Porta', 'reverse' => 'Proxy: reverse',
    'balancer' => 'Proxy: Balancer', 'failover' => 'Proxy: FailOver'];
const SITES_KIND_HELP = ['web' => 'un normale sito, con file e PHP su questo server',
    'port' => 'un\'app di questo server in ascolto su 127.0.0.1, per esempio Docker', 'reverse' => 'inoltra a un server interno',
    'balancer' => 'divide il traffico tra più server', 'failover' => 'usa il primo server raggiungibile, in ordine'];
/** I siti creati prima della 0.16.0 non hanno KIND */
function sites_kind(array $s): string {
    $k = $s['KIND'] ?? '';
    return isset(SITES_KINDS[$k]) ? $k : (($s['PROXY'] ?? '') !== '' ? 'port' : 'web');
}
function sites_is_proxy(string $kind): bool { return in_array($kind, ['reverse', 'balancer', 'failover'], true); }
function sites_kind_badge(array $s): string {
    $k = sites_kind($s);
    return '<span class="badge kind k-' . $k . '">' . h(SITES_KINDS[$k]) . '</span>';
}

/** Impostazioni di un proxy: server collegati, controlli e regole (file .proxy, formato in lib/proxy.sh) */
const SITES_SPEC0 = ['servers' => [], 'host' => 'site', 'tls' => 'verify', 'pins' => [], 'check' => '', 'every' => '10',
    'sticky' => 'yes', 'public' => 'no', 'rules' => []];
function sites_spec(string $fqdn): array {
    $sp = SITES_SPEC0;
    $f = cfg('sites_meta_dir', '/etc/server-setup/sites') . '/' . $fqdn . '.proxy';
    foreach (is_file($f) ? (file($f, FILE_IGNORE_NEW_LINES) ?: []) : [] as $l) {
        $c = explode("\t", $l);
        switch ($c[0]) {
            case 'server': $sp['servers'][] = [$c[1] ?? '', $c[2] ?? '1']; break;
            case 'pin':    $sp['pins'][$c[1] ?? ''] = $c[2] ?? ''; break;
            case 'check':  $sp['check'] = ($c[1] ?? '-') === '-' ? '' : $c[1]; $sp['every'] = $c[2] ?? '10'; break;
            case 'rule':   $sp['rules'][] = [$c[1] ?? '', $c[2] ?? '', $c[3] ?? '']; break;
            case 'host': case 'tls': case 'sticky': case 'public': $sp[$c[0]] = $c[1] ?? ''; break;
        }
    }
    return $sp;
}
/** Impostazioni del proxy dal modulo web. I controlli completi li fa lib/proxy.sh, per ogni valore. */
function sites_spec_post(string $kind, array $pins = []): array {
    $list = fn(string $k): array => array_map(fn($v) => is_string($v) ? trim(preg_replace('/[\x00-\x1f]+/', ' ', $v)) : '',
        array_slice(array_values((array)($_POST[$k] ?? [])), 0, 200));
    $sp = SITES_SPEC0;
    $w = $list('srv_weight');
    foreach ($list('srv_url') as $i => $u) {
        if ($u === '') continue;
        if (!str_contains($u, '://')) $u = 'http://' . $u;
        $sp['servers'][] = [rtrim($u, '/'), ($w[$i] ?? '') !== '' ? $w[$i] : '1'];
    }
    $from = $list('rule_from'); $to = $list('rule_to');
    foreach ($list('rule_action') as $i => $a) {
        if (($from[$i] ?? '') === '' && ($to[$i] ?? '') === '') continue;
        $sp['rules'][] = [$a, $from[$i] ?? '', $to[$i] ?? ''];
    }
    $one = fn(string $k): string => trim(preg_replace('/[\x00-\x1f]+/', ' ', post($k)));
    $sp['host'] = post('send_host') === 'server' ? 'server' : 'site';
    $sp['tls'] = post('tls') === 'pin' ? 'pin' : 'verify';
    $sp['check'] = $one('check'); $sp['every'] = $one('every') ?: '10';
    $sp['sticky'] = $kind !== 'balancer' || post('sticky') === '1' ? 'yes' : 'no';
    $sp['public'] = post('public') === '1' ? 'yes' : 'no';
    $sp['pins'] = $sp['tls'] === 'pin' ? $pins : [];
    return $sp;
}
function sites_spec_text(array $sp): string {
    $l = [];
    foreach ($sp['servers'] as $x) $l[] = ['server', $x[0], $x[1]];
    foreach (['host', 'tls', 'sticky', 'public'] as $k) $l[] = [$k, $sp[$k]];
    foreach ($sp['pins'] as $u => $x) $l[] = ['pin', $u, $x];
    $l[] = ['check', $sp['check'] === '' ? '-' : $sp['check'], $sp['every']];
    foreach ($sp['rules'] as $x) $l[] = array_merge(['rule'], $x);
    return implode("\n", array_map(fn($x) => implode("\t", $x), $l)) . "\n";
}
/** Campi dei tipi di sito nel modulo: ogni blocco data-kinds compare solo per i tipi indicati (assets/proxy.js) */
function sites_kind_fields(string $kind, string $port, array $sp): string {
    $opts = '';
    foreach (SITES_KINDS as $k => $l) $opts .= '<option value="' . $k . '" data-help="' . h(SITES_KIND_HELP[$k]) . '"' . ($k === $kind ? ' selected' : '') . ($k === 'web' ? ' data-default' : '') . '>' . h($l) . '</option>';
    $srvRow = fn(string $u, string $w) => '<tr><td class="ord"></td><td><input name="srv_url[]" data-label="Server" value="' . h($u) . '" placeholder="http://192.168.1.20:8080" spellcheck="false" autocomplete="off"></td>'
        . '<td data-kinds="balancer"><input name="srv_weight[]" data-label="Peso" class="num" inputmode="numeric" value="' . h($w) . '"></td><td class="actions"><button type="button" class="btn small" data-up title="Sposta su">↑</button> <button type="button" class="btn small" data-del title="Togli">✕</button></td></tr>';
    $act = ['rewrite' => 'Riscrivi percorso', '302' => 'Reindirizza (302, temporaneo)', '301' => 'Reindirizza (301, definitivo)'];
    $ruleRow = function (string $a, string $f, string $t) use ($act) {
        $o = '';
        foreach ($act as $k => $l) $o .= '<option value="' . $k . '"' . ((string)$k === $a ? ' selected' : '') . '>' . h($l) . '</option>';
        return '<tr><td class="ord"></td><td><select name="rule_action[]">' . $o . '</select></td><td><input name="rule_from[]" data-label="Da" value="' . h($f) . '" placeholder="/vecchio/*" spellcheck="false"></td>'
            . '<td><input name="rule_to[]" data-label="A" value="' . h($t) . '" placeholder="/nuovo/*" spellcheck="false"></td><td class="actions"><button type="button" class="btn small" data-up title="Sposta su">↑</button> <button type="button" class="btn small" data-del title="Togli">✕</button></td></tr>';
    };
    $srv = ''; foreach ($sp['servers'] ?: [['', '1']] as $x) $srv .= $srvRow($x[0], $x[1]);
    $rules = ''; foreach ($sp['rules'] as $x) $rules .= $ruleRow($x[0], $x[1], $x[2]);
    $sel = fn(string $k, string $v) => $sp[$k] === $v ? ' selected' : '';
    return '
<label>Tipo di sito <select name="kind" data-kind-select>' . $opts . '</select></label>
<p class="muted" data-kind-help>' . h(SITES_KIND_HELP[$kind]) . '</p>
<div data-kinds="port"><label>Porta locale <input name="proxy" data-label="Porta locale" class="num" inputmode="numeric" pattern="[0-9]{1,5}" value="' . h($port) . '" placeholder="8080"
 data-hint="numero di porta da 1 a 65535"></label>
<p class="muted">Porta su cui l\'app ascolta in <code>127.0.0.1</code>. Il sito non usa PHP.</p></div>
<div data-kinds="reverse balancer failover" class="proxy-box">
<h3>Server collegati</h3>
<p class="muted"><span data-kinds="reverse">Un solo indirizzo, anche con un percorso (<code>http://192.168.1.20:8080/app</code>).</span>
<span data-kinds="balancer">Un server con peso 2 riceve il doppio delle richieste di uno con peso 1.</span>
<span data-kinds="failover">Almeno due, in ordine: il primo è il principale, gli altri entrano in funzione se i precedenti non rispondono.</span></p>
<table class="rows" data-rows="srv"><tbody>' . $srv . '</tbody></table>
<template data-row="srv">' . $srvRow('', '1') . '</template>
<p data-kinds="balancer failover"><button type="button" class="btn small" data-add="srv">+ Aggiungi server</button></p>
<label class="check"><input type="checkbox" name="public" value="1"' . ($sp['public'] === 'yes' ? ' checked' : '') . '> Ammetti server con indirizzo pubblico (il traffico esce dalla rete interna)</label>
<label class="check" data-kinds="balancer"><input type="checkbox" name="sticky" value="1" data-default' . ($sp['sticky'] === 'yes' ? ' checked' : '') . '> <span>Ogni visitatore resta sullo stesso server (cookie <code>srvroute</code>)</span></label>
<div class="row"><label>Pagina di controllo (facoltativa) <input name="check" value="' . h($sp['check']) . '" placeholder="es. /salute" pattern="/[A-Za-z0-9._~/\-]*" data-hint="percorso che inizia con /"></label>
<label>Ogni (secondi) <input name="every" class="num" inputmode="numeric" pattern="[0-9]{1,3}" value="' . h($sp['every']) . '" data-hint="da 5 a 300"></label></div>
<p class="muted">Un server la cui pagina di controllo dà errore viene escluso finché non torna a funzionare.
<span data-kinds="balancer failover">Senza pagina si controlla solo che il server accetti collegamenti.</span></p>
<label>Certificato dei server <code>https://</code> <select name="tls">
<option value="verify"' . $sel('tls', 'verify') . '>di un\'autorità riconosciuta, con il nome del server</option>
<option value="pin"' . $sel('tls', 'pin') . '>autofirmato: confermo l\'impronta</option></select></label>
<label>Nome inviato ai server <select name="send_host">
<option value="site"' . $sel('host', 'site') . '>quello del sito</option>
<option value="server"' . $sel('host', 'server') . '>quello del server collegato</option></select></label>
<p class="muted">Con un server <code>https://</code> e certificato di un\'autorità riconosciuta si invia sempre il nome del server.
Il nome chiesto dal visitatore arriva comunque in <code>X-Forwarded-Host</code>.</p>
<h3>Regole di rewrite</h3>
<p class="muted">Vale la prima che corrisponde. <code>*</code> in fondo è il resto del percorso: da <code>/vecchio/*</code> a <code>/nuovo/*</code>. Una riga vuota non viene salvata.</p>
<table class="rows" data-rows="rule"><tbody>' . $rules . '</tbody></table>
<template data-row="rule">' . $ruleRow('rewrite', '', '') . '</template>
<p><button type="button" class="btn small" data-add="rule">+ Aggiungi regola</button></p>
</div>';
}

/** Argomenti di site-add per il tipo scelto; ['error', messaggio] se non validi */
function sites_kind_args(string $kind, ?array $site = null): array {
    if ($kind === 'port') {
        $port = post('proxy');
        if (!preg_match('/^[1-9][0-9]{0,4}$/', $port) || (int)$port > 65535) return ['error', 'Porta locale non valida (da 1 a 65535)'];
        return ['--proxy', $port];
    }
    if (sites_is_proxy($kind)) return ['--kind', $kind, '--spec', '-'];
    $args = $site !== null && sites_kind($site) !== 'web' ? ['--no-proxy'] : [];
    $php = post('php');
    if ($php === 'no') $args[] = '--no-php'; elseif ($php !== '') array_push($args, '--php', $php);
    return $args;
}
function sites_kind_post(): string { $k = post('kind', 'web'); return isset(SITES_KINDS[$k]) ? $k : 'web'; }

/**
 * run_action() per site-add. Se un server interno ha un certificato autofirmato non ancora
 * accettato apre la pagina di conferma.
 */
function sites_apply(string $label, array $args, ?array $sp, string $fqdn): bool {
    if ($sp === null) return run_action($label, $args);
    $r = helper($args, sites_spec_text($sp));
    $pins = [];
    foreach (preg_split('/\R/', $r['err']) as $l) {
        $c = explode("\t", $l);
        if ($c[0] === 'PIN' && count($c) === 5) $pins[] = array_slice($c, 1);
    }
    if (!$r['ok'] && $pins) {
        $_SESSION['site_pins'] = ['label' => $label, 'args' => $args, 'spec' => $sp, 'fqdn' => $fqdn, 'pins' => $pins];
        redirect('/sites/pins');
    }
    $srv = implode(' ', array_column($sp['servers'], 0));
    audit('site-add ' . ($args[1] ?? ''), implode(' ', array_slice($args, 1)) . ' | ' . substr($srv, 0, 500) . ' | regole: ' . count($sp['rules']), $r['ok']);
    flash($r['ok'] ? 'ok' : 'error', $label . ($r['ok'] ? ': completato.' : ': non riuscito.'), trim($r['out'] . "\n" . $r['err']));
    return $r['ok'];
}
/** Utente FTP chiesto insieme al sito */
function sites_new_ftp(array $n): void {
    if (($n['ftp'] ?? '') === '') return;
    if (run_action('Utente FTP ' . $n['ftp'], ['ftp', 'user-add', $n['ftp'], $n['fqdn'], 'full', '--by', current_user()], $n['pw'] . "\n") && $n['gen']) {
        flash('ok', 'Password FTP generata per ' . $n['ftp'] . ': ' . $n['pw'], 'Copiala ora: non verrà più mostrata.');
    }
}

/** Stato dei server collegati di tutti i proxy: [fqdn => [ok|down|unknown, ...]] */
function sites_states(): array {
    $out = [];
    foreach (helper_rows(['site-servers']) as $r) $out[$r[0]][] = $r[1] ?? 'unknown';
    return $out;
}
/** Riassunto dello stato: "2 su 2", "1 su 2, usa la riserva" */
function sites_state_badge(string $kind, array $st): string {
    $n = count($st); $ok = count(array_keys($st, 'ok', true));
    if (!$n || in_array('unknown', $st, true)) return '';
    if ($ok === 0) return '<span class="badge bad">nessun server attivo</span>';
    if ($n === 1) return '<span class="badge ok">server attivo</span>';
    return '<span class="badge ' . ($ok === $n ? 'ok' : 'warn') . '">' . $ok . ' su ' . $n . ($kind === 'failover' && $st[0] !== 'ok' ? ', usa la riserva' : '') . '</span>';
}

/** Colonna «PHP / destinazione» */
function sites_php_label(array $s): string {
    $k = sites_kind($s);
    if ($k === 'port') return 'inoltro a :' . ($s['PROXY'] ?? '');
    if ($k !== 'web') {
        $l = array_column(sites_spec($s['FQDN'])['servers'], 0);
        return count($l) === 1 ? preg_replace('#^http://#', '', $l[0]) : count($l) . ' server';
    }
    return ($s['PHP'] ?? 'no') === 'no' ? 'statico' : 'PHP ' . $s['PHP'];
}

/** Valore del filtro PHP nell'elenco dei siti */
function sites_php_filter(array $s): string {
    if (sites_kind($s) !== 'web') return 'non usato (inoltro)';
    return ($s['PHP'] ?? 'no') === 'no' ? 'statico' : 'PHP ' . $s['PHP'];
}

/** Tipo di HTTPS salvato: yes = Let's Encrypt, self = autofirmato, no */
function sites_ssl(array $s): string { return in_array($s['SSL'] ?? 'no', ['yes', 'self'], true) ? $s['SSL'] : 'no'; }
function sites_ssl_badge(array $s): string {
    return match (sites_ssl($s)) {
        'yes' => '<span class="badge ok">HTTPS</span>',
        'self' => '<span class="badge ok">HTTPS</span> <small class="muted">autofirmato</small>',
        default => '<span class="badge off">HTTP</span>',
    };
}

/** Porte ammesse oltre a 80 e 443: [porta => http|https] (vedi lib/ports.sh) */
function sites_ports(): array {
    $out = []; $f = dirname(cfg('sites_meta_dir', '/etc/server-setup/sites')) . '/web-ports';
    foreach (is_file($f) ? (file($f, FILE_IGNORE_NEW_LINES) ?: []) : [] as $l) {
        $c = explode("\t", $l);
        if (count($c) === 2 && preg_match('/^[0-9]{4,5}$/', $c[0]) && in_array($c[1], ['http', 'https'], true)) $out[$c[0]] = $c[1];
    }
    return $out;
}
function sites_port_field(string $cur): string {
    $o = '';
    foreach (sites_ports() as $p => $proto) $o .= '<option value="' . h((string)$p) . '"' . ((string)$p === $cur ? ' selected' : '') . '>' . h($p . ' (' . strtoupper($proto) . ')') . '</option>';
    return '<label>Porta <select name="port"><option value="0" data-default>80 e 443 (normali)</option>' . $o . '</select></label>
<p class="muted">' . ($o === '' ? 'Le altre porte si ammettono in ' . link_if('/system?tab=apache#ports', 'Sistema, scheda Apache') . '.'
        : 'Una porta diversa sostituisce 80 e 443: la porta 80 rimanda a quella scelta. Una porta HTTPS richiede un certificato, una HTTP non lo ammette.') . '</p>';
}
/** Porta scelta nel modulo; '0' = porte normali, null se non ammessa */
function sites_port_post(): ?string {
    $p = post('port', '0');
    return $p === '0' || $p === '' ? '0' : (isset(sites_ports()[$p]) ? $p : null);
}
function sites_url(array $s): string {
    return (sites_ssl($s) !== 'no' ? 'https://' : 'http://') . $s['FQDN'] . (($s['PORT'] ?? '') !== '' ? ':' . $s['PORT'] : '');
}

function sites_alias_args(string $raw): array {
    $args = [];
    foreach (preg_split('/[\s,]+/', strtolower(trim($raw))) as $a) {
        if ($a === '') continue;
        if (!preg_match(RE_DOMAIN, $a)) { flash('error', "Alias non valido: $a"); return ['error']; }
        $args[] = '--alias'; $args[] = $a;
    }
    return $args;
}

/** Spazio su disco per sito: [fqdn => [httpdocs, logs]] e ora del calcolo */
function sites_du(bool $refresh = false): array {
    $r = helper($refresh ? ['site-du', '--refresh'] : ['site-du']);
    $out = []; $time = 0;
    foreach (preg_split('/\R/', trim($r['out'])) as $l) {
        if (str_starts_with($l, '# ')) { $time = (int)substr($l, 2); continue; }
        $c = explode("\t", $l);
        if (count($c) === 3) $out[$c[0]] = [(int)$c[1], (int)$c[2]];
    }
    return [$out, $time];
}
/** Testo per le celle strette: un nome lungo (dominio, database, indirizzo) può andare a capo dopo . _ / : */
function sites_wrap(string $s): string { return preg_replace('~[._/:]+~', '$0<wbr>', h($s)); }
function sites_bytes(int $b): string {
    foreach (['GB' => 1073741824, 'MB' => 1048576, 'KB' => 1024] as $u => $v) {
        if ($b >= $v) return number_format($b / $v, $b >= 10 * $v ? 0 : 1, ',', '.') . ' ' . $u;
    }
    return $b . ' B';
}
/** Radice dal modulo: '' = httpdocs; null se non valida */
function sites_docroot_post(): ?string {
    $d = trim(post('docroot'), " /");
    if ($d === '') return '';
    if (!preg_match('#^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$#', $d) || str_contains("/$d/", '/../') || str_contains("/$d/", '/./') || strlen($d) > 200) return null;
    return $d;
}

/** Domini già presenti sul server (siti, posta, zone DNS), per la scelta nel nuovo sito */
function sites_known_domains(): array {
    $doms = [];
    foreach (sites_all() as $s) if (!empty($s['DOMAIN'])) $doms[$s['DOMAIN']] = 'sito';
    $info = server_info();
    if (($info['mail'] ?? 'no') === 'yes') foreach (helper_rows(['mail-domain-list']) as $r) $doms[$r[0]] ??= 'posta';
    if (($info['dns'] ?? 'no') === 'yes') foreach (helper_rows(['dns', 'zone-list']) as $r) $doms[$r[0]] ??= 'zona DNS';
    ksort($doms);
    return array_filter($doms, fn($k) => (bool)preg_match(RE_DOMAIN, (string)$k), ARRAY_FILTER_USE_KEY);
}

/** Campi del modulo "Nuovo sito" conservati in caso di errore (la password FTP no) */
const SITES_DRAFT_FIELDS = ['host', 'domain', 'php', 'kind', 'proxy', 'port', 'aliases', 'ssl', 'docroot', 'db', 'ftp', 'ftp_user'];
function sites_new_fail(string $msg = ''): never {
    if ($msg !== '') flash('error', $msg);
    $d = [];
    foreach (SITES_DRAFT_FIELDS as $k) $d[$k] = substr(post($k), 0, 1000);
    $d['spec'] = sites_spec_post(sites_kind_post());
    $_SESSION['site_draft'] = $d;
    redirect('/sites/new');
}

/** Dimensione dei database del sito in byte (null se non ne ha o MariaDB manca) */
function sites_db_bytes(array $s, array $dbs): ?int {
    $names = array_filter(explode(' ', $s['DB'] ?? ''));
    if (!$names) return null;
    $tot = 0;
    foreach ($names as $n) if (isset($dbs[$n])) $tot += (int)round((float)$dbs[$n]['mb'] * 1048576);
    return $tot;
}

/** Il sito legge i .htaccess? Senza scelta propria vale l'impostazione del server */
function sites_htaccess(array $s): bool {
    $v = $s['HTACCESS'] ?? '';
    return ($v !== '' ? $v : (server_info()['htaccess_default'] ?? 'no')) === 'yes';
}
/** Nome proposto per l'utente FTP: host.dominio, al massimo 32 caratteri */
function sites_ftp_name(string $fqdn): string { return rtrim(substr($fqdn, 0, 32), '.-'); }

/** Motivi per cui un modulo serve al sito (colonna "motivi" di modules-check) */
const SITES_MOD_WHY = ['richiesto' => 'indicato qui sotto', 'php' => 'PHP del sito', 'https' => 'HTTPS',
    'inoltro' => 'inoltro ad altri server o porte', 'htaccess' => 'file .htaccess'];

/** Elenco di moduli dal modulo web: nomi separati da spazi o virgole; null se non valido */
function sites_modules_post(string $k): ?string {
    $l = array_values(array_unique(array_filter(preg_split('/[\s,]+/', post($k)))));
    if (count($l) > 60) return null;
    foreach ($l as $m) if (!preg_match('/^[A-Za-z0-9][A-Za-z0-9_.-]{0,40}$/', $m)) return null;
    return implode(' ', $l);
}

return [
    'id' => 'sites', 'title' => 'Siti web', 'path' => '/sites', 'order' => 20,
    'access' => [
        'GET /sites' => 'sites.view', 'POST /sites/du' => 'sites.view', 'GET /sites/new' => 'sites.manage', 'POST /sites/new' => 'sites.manage',
        'GET /sites/view' => 'sites.view', 'POST /sites/update' => 'sites.manage', 'POST /sites/modules' => 'sites.manage', 'POST /sites/htaccess' => 'sites.manage',
        'GET /sites/pins' => 'sites.manage', 'POST /sites/pins' => 'sites.manage', 'POST /sites/servers-test' => 'sites.manage',
        'POST /sites/ssl' => 'sites.manage', 'POST /sites/enable' => 'sites.manage', 'POST /sites/db-credentials' => 'sites.secrets',
        'POST /sites/cert' => 'sites.secrets', 'POST /sites/disable' => 'sites.manage', 'POST /sites/delete' => 'sites.manage',
    ],
    'routes' => [
        'GET /sites' => function () {
            $rows = '';
            [$du, $duTime] = sites_du();
            $dbs = function_exists('db_list') ? db_list() : [];
            $all = sites_all();
            $states = array_filter($all, fn($s) => sites_is_proxy(sites_kind($s))) ? sites_states() : [];
            $fv = [];   // valori per i filtri
            foreach ($all as $s) {
                $fv['dominio'][] = $s['DOMAIN'] ?? '';
                $fv['php'][] = sites_php_filter($s);
            }
            foreach ($all as $s) {
                $d = $du[$s['FQDN']] ?? null;
                $attrs = filter_row([
                    'dominio' => $s['DOMAIN'] ?? '',
                    'sito' => trim($s['FQDN'] . ' ' . ($s['ALIASES'] ?? '')),
                    'tipo' => sites_kind($s),
                    'php' => sites_php_filter($s),
                    'proto' => sites_ssl($s),
                    'porta' => ($s['PORT'] ?? '') ?: 'std',
                    'stato' => ($s['ENABLED'] ?? 'yes') === 'yes' ? 'on' : 'off',
                    'dim' => $d === null ? '' : (string)($d[0] + $d[1]),
                ] + bk_col_values('site', $s['FQDN']));
                $space = $d === null ? '<td colspan="3" class="muted">—</td>'
                    : '<td class="num">' . h(sites_bytes($d[0])) . '</td><td class="num">' . h(sites_bytes($d[1])) . '</td><td class="num"><b>' . h(sites_bytes($d[0] + $d[1])) . '</b></td>';
                $url = sites_url($s);
                $rows .= '<tr' . $attrs . '><td><a href="/sites/view?fqdn=' . h(urlencode($s['FQDN'])) . '"><b>' . sites_wrap($s['FQDN']) . '</b></a>'
                    . '<br><small>' . sites_wrap($s['ALIASES'] ?? '') . '</small></td>'
                    . '<td>' . sites_kind_badge($s) . '</td>'
                    . '<td>' . sites_wrap(sites_php_label($s)) . (($sb = sites_state_badge(sites_kind($s), $states[$s['FQDN']] ?? [])) !== '' ? '<br>' . $sb : '') . '</td>'
                    . '<td>' . sites_ssl_badge($s) . (($s['PORT'] ?? '') !== '' ? '<br><small>porta ' . h($s['PORT']) . '</small>' : '') . '</td>'
                    . $space
                    . (($dbb = sites_db_bytes($s, $dbs)) === null ? '<td class="num muted">—</td>'
                        : '<td class="num">' . h(sites_bytes($dbb)) . '<br><small class="muted names">' . str_replace(' ', '<br>', sites_wrap($s['DB'])) . '</small></td>')
                    . bk_col('site', $s['FQDN'])
                    . '<td>' . badge(($s['ENABLED'] ?? 'yes') === 'yes') . '</td>'
                    . '<td class="nowrap"><a href="' . h($url) . '" target="_blank" rel="noopener">apri ↗</a></td></tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="12" class="muted">Nessun sito.' . (can_route('GET /sites/new') ? ' Creane uno con il pulsante qui sopra.' : '') . '</td></tr>';
            page('Siti web', (can_route('GET /sites/new') ? '<p><a class="btn primary" href="/sites/new">+ Nuovo sito</a></p>' : '') . '
<section class="card">' . ($all ? filter_bar('sites-table', [
                ['key' => 'dominio', 'label' => 'Dominio', 'type' => 'multi', 'options' => filter_options($fv['dominio'] ?? [])],
                ['key' => 'sito', 'label' => 'Sito', 'type' => 'text', 'placeholder' => 'es. www, shop'],
                ['key' => 'tipo', 'label' => 'Tipo', 'type' => 'multi', 'options' => SITES_KINDS],
                ['key' => 'php', 'label' => 'PHP', 'type' => 'multi', 'options' => filter_options($fv['php'] ?? [])],
                ['key' => 'proto', 'label' => 'Protocollo', 'type' => 'multi', 'options' => ['yes' => 'HTTPS Let\'s Encrypt', 'self' => 'HTTPS autofirmato', 'no' => 'solo HTTP']],
                ['key' => 'porta', 'label' => 'Porta', 'type' => 'multi', 'options' => ['std' => '80 e 443'] + array_combine(array_keys(sites_ports()), array_keys(sites_ports()))],
                ['key' => 'stato', 'label' => 'Stato', 'type' => 'multi', 'options' => ['on' => 'attivo', 'off' => 'sospeso']],
                ['key' => 'dim', 'label' => 'Dimensione totale (MB)', 'type' => 'range', 'unit' => 1048576],
                ...bk_col_filters(),
            ]) : '') . '<div class="table-x"><table id="sites-table"><tr><th>Sito</th><th>Tipo</th><th>PHP / destinazione</th><th>Protocollo</th>
<th class="num" title="httpdocs">Sito</th><th class="num" title="logs">Log</th><th class="num">Totale</th><th class="num" title="database del sito">Database</th>' . bk_col_head() . '<th>Stato</th><th></th></tr>'
                . $rows . '</table></div>
<p class="muted">Spazio su disco: «Sito» è la cartella httpdocs, «Log» la cartella logs, «Totale» la loro somma.
«Database» è la dimensione dei database del sito (dati e indici, letta ora da MariaDB) e non è compresa nel totale. Sito e log calcolati '
                . ($duTime ? 'alle ' . h(date('H:i', $duTime)) : '—') . ' (si aggiorna ogni 10 minuti). '
                . button_form('/sites/du', [], 'Ricalcola ora', 'small') . '</p></section>');
        },

        'POST /sites/du' => function () {
            sites_du(true);
            redirect('/sites');
        },

        'GET /sites/new' => function () {
            $info = server_info();
            $le = ($info['le_email'] ?? 'no') === 'yes';
            $php0 = $info['php_default'] ?? '';
            $d = ($_SESSION['site_draft'] ?? []) + ['host' => '', 'domain' => '', 'php' => $php0,
                'kind' => get('proxy') !== '' ? 'port' : 'web', 'proxy' => get('proxy'), 'spec' => SITES_SPEC0, 'port' => '', 'aliases' => '',
                'ssl' => '', 'docroot' => '', 'db' => '', 'ftp' => '', 'ftp_user' => ''];
            unset($_SESSION['site_draft']);
            $opts = '';
            foreach (sites_known_domains() as $dom => $src) $opts .= '<option value="' . h($dom) . '" label="' . h($dom . ' (' . $src . ')') . '"></option>';
            $sel = fn(string $v) => $d['ssl'] === $v ? ' selected' : '';
            $chk = fn(string $k) => $d[$k] === '1' ? ' checked' : '';
            page('Nuovo sito', '
<form method="post" action="/sites/new" class="card narrow wide-proxy" data-busy data-validate novalidate>' . csrf_field() . '
<div class="row"><label>Host <input name="host" value="' . h($d['host']) . '" placeholder="www" pattern="[a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?" required
 data-hint="solo lettere minuscole, numeri e trattini (es. www)"></label>
<label>Dominio <input name="domain" list="known-domains" value="' . h($d['domain']) . '" placeholder="esempio.it" autocomplete="off" required
 pattern="([a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?\.)+[a-z]{2,}" data-hint="nome di dominio non valido (es. esempio.it)"></label></div>
<datalist id="known-domains">' . $opts . '</datalist>
<p class="muted">Il sito sarà <code>host.dominio</code>; con host <code>www</code> risponde anche il dominio senza www.
' . ($opts !== '' ? 'Nel campo Dominio puoi scegliere uno dei domini già presenti sul server oppure scriverne uno nuovo. ' : '') . '
I file vanno in <code>' . h(cfg('web_root', '/home/web')) . '/dominio/host/httpdocs</code>.</p>
' . sites_kind_fields(isset(SITES_KINDS[$d['kind']]) ? $d['kind'] : 'web', $d['proxy'], $d['spec']) . '
<div data-kinds="web"><label>PHP <select name="php">' . sites_php_options($d['php'], true, $php0) . '</select></label></div>
<label>Alias aggiuntivi (separati da spazio) <input name="aliases" value="' . h($d['aliases']) . '" placeholder="altro-dominio.it"></label>
<label>HTTPS <select name="ssl">
<option value="" data-default>No, solo HTTP</option>
<option value="le"' . ($le ? $sel('le') : ' disabled') . '>Certificato Let\'s Encrypt' . ($le ? '' : ' (imposta LE_EMAIL nella configurazione)') . '</option>
<option value="self"' . $sel('self') . '>Certificato autofirmato</option></select></label>
<p class="muted">Let\'s Encrypt: il DNS del sito deve già puntare a questo server. Autofirmato: creato subito da questo server,
per siti interni o di prova; il browser mostra un avviso finché il certificato non viene accettato.</p>
' . sites_port_field($d['port']) . '
<div data-kinds="web">
<label>Radice del sito dentro httpdocs (facoltativa) <input name="docroot" value="' . h($d['docroot']) . '" placeholder="es. public" pattern="[A-Za-z0-9._/\-]*"
 data-hint="percorso dentro httpdocs, es. public"></label>
<p class="muted">Vuota = <code>httpdocs</code>. Con <code>public</code> Apache serve <code>httpdocs/public</code> (Laravel, Symfony...); PHP può comunque leggere tutto httpdocs.</p>
<label class="check"><input type="checkbox" name="db" value="1"' . $chk('db') . '> Crea un database MariaDB dedicato</label>'
                . (($info['ftp'] ?? 'no') === 'yes' ? '
<label class="check"><input type="checkbox" name="ftp" value="1"' . $chk('ftp') . '> Crea un utente FTP con accesso a tutto il sito</label>
<div class="row"><label>Utente FTP <input name="ftp_user" value="' . h($d['ftp_user']) . '" pattern="[a-z0-9][a-z0-9._\-]{2,31}" placeholder="host.dominio"
 data-required-with="ftp" data-ftp-name data-hint="3-32 caratteri: lettere minuscole, numeri, . _ -"></label>
<label>Password FTP (vuota = generata) <input type="password" name="ftp_password" minlength="10" autocomplete="new-password"
 data-hint="almeno 10 caratteri"></label></div>'
                    . ($d['ftp'] === '1' ? '<p class="muted">Per sicurezza la password FTP non viene conservata: inseriscila di nuovo o lasciala vuota per generarla.</p>' : '') : '') . '
</div>
<div class="buttons"><button class="btn primary">Crea sito</button> <button type="button" class="btn" data-clear>Svuota valori</button></div></form>
<script nonce="' . csp_nonce() . '">
// Utente FTP proposto: host.dominio, finché non viene scritto a mano
(function () {
  var u = document.querySelector("[data-ftp-name]");
  if (!u) return;
  var f = u.form, last = "";
  function name() {
    var h = f.elements.host.value.trim().toLowerCase(), d = f.elements.domain.value.trim().toLowerCase();
    return h && d ? (h + "." + d).slice(0, 32).replace(/[.-]+$/, "") : "";
  }
  function fill() {
    if (u.value !== "" && u.value !== last) return;
    last = name(); u.value = last; u.classList.remove("invalid");
  }
  if (u.value === name()) last = u.value;
  f.elements.host.addEventListener("input", fill);
  f.elements.domain.addEventListener("input", fill);
  f.elements.domain.addEventListener("change", fill);
  fill();
})();
</script>' . asset_script('proxy.js'),
                ['Siti web' => '/sites', 'Nuovo' => '']);
        },

        'POST /sites/new' => function () {
            $domain = strtolower(post('domain')); $host = strtolower(post('host'));
            // Controlla tutti i campi e segnala insieme gli errori
            $err = [];
            if ($host === '') $err[] = 'Host: campo obbligatorio';
            elseif (!preg_match(RE_HOST, $host)) $err[] = 'Host non valido (lettere minuscole, numeri e trattini)';
            if ($domain === '') $err[] = 'Dominio: campo obbligatorio';
            elseif (!preg_match(RE_DOMAIN, $domain)) $err[] = 'Dominio non valido (es. esempio.it)';
            $kind = sites_kind_post();
            $pa = sites_kind_args($kind);
            if (($pa[0] ?? '') === 'error') $err[] = $pa[1];
            $sp = sites_is_proxy($kind) ? sites_spec_post($kind) : null;
            if ($sp && !$sp['servers']) $err[] = 'Indica almeno un server collegato';
            $al = [];
            foreach (preg_split('/[\s,]+/', strtolower(post('aliases'))) as $a) {
                if ($a === '') continue;
                if (!preg_match(RE_DOMAIN, $a)) { $err[] = "Alias non valido: $a"; continue; }
                array_push($al, '--alias', $a);
            }
            $port = sites_port_post(); $ssl = post('ssl');
            if ($port === null) $err[] = 'Porta non ammessa';
            elseif ($port !== '0' && sites_ports()[$port] === 'https' && $ssl === '') $err[] = "La porta $port è HTTPS: scegli un certificato";
            elseif ($port !== '0' && sites_ports()[$port] === 'http' && $ssl !== '') $err[] = "La porta $port è HTTP: scegli «No, solo HTTP» o una porta HTTPS";
            $root = sites_docroot_post();
            if ($root === null) $err[] = 'Radice non valida: percorso dentro httpdocs, es. public';
            if ($kind !== 'web') $root = '';
            $ftp = $kind === 'web' && post('ftp') === '1'; $ftpUser = strtolower(post('ftp_user')); $ftpPw = (string)($_POST['ftp_password'] ?? ''); $ftpGen = false;
            if ($ftp && $ftpUser === '' && $host !== '' && $domain !== '') $ftpUser = sites_ftp_name("$host.$domain");
            if ($ftp) {
                if ($ftpUser === '') $err[] = 'Utente FTP: campo obbligatorio se si crea l\'utente FTP';
                elseif (!preg_match('/^[a-z0-9][a-z0-9._-]{2,31}$/', $ftpUser)) $err[] = 'Nome utente FTP non valido (3-32 caratteri: lettere minuscole, numeri, . _ -)';
                if ($ftpPw !== '' && strlen($ftpPw) < 10) $err[] = 'La password FTP deve avere almeno 10 caratteri';
            }
            if (!$err && is_file(cfg('sites_meta_dir', '/etc/server-setup/sites') . "/$host.$domain.conf")) {
                $err[] = "Il sito $host.$domain esiste già: modificalo dalla sua scheda";
            }
            if ($err) sites_new_fail(count($err) === 1 ? $err[0] . '.' : 'Controlla i campi: ' . implode('; ', $err) . '.');

            $args = array_merge(['site-add', $domain, $host], $pa, $al);
            if ($port !== '0') array_push($args, '--port', $port);
            if ($ssl === 'le' || $ssl === '1') $args[] = '--ssl'; elseif ($ssl === 'self') $args[] = '--ssl-self';
            if ($kind === 'web' && post('db') === '1') $args[] = '--db';
            if ($root !== '') array_push($args, '--docroot', $root);
            if ($ftp && $ftpPw === '') {
                $alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
                for ($i = 0; $i < 16; $i++) $ftpPw .= $alphabet[random_int(0, strlen($alphabet) - 1)];
                $ftpGen = true;
            }
            $next = ['fqdn' => "$host.$domain", 'ftp' => $ftp ? $ftpUser : '', 'pw' => $ftpPw, 'gen' => $ftpGen];
            if (!sites_apply("Creazione di $host.$domain", $args, $sp, "$host.$domain")) sites_new_fail();
            sites_new_ftp($next);
            redirect('/sites/view?fqdn=' . urlencode("$host.$domain"));
        },

        'GET /sites/view' => function () {
            $s = sites_current();
            $fqdn = $s['FQDN']; $q = 'fqdn=' . urlencode($fqdn);
            // credenziali del database chieste con «Mostra credenziali»: mostrate una volta sola
            $creds = $_SESSION['site_creds'][$fqdn] ?? null;
            unset($_SESSION['site_creds']);
            if ($creds !== null) header('Cache-Control: no-store');
            $enabled = ($s['ENABLED'] ?? 'yes') === 'yes';
            $mode = sites_ssl($s);
            $ssl = $mode !== 'no';
            $le = (server_info()['le_email'] ?? 'no') === 'yes';
            $log = in_array(get('log'), ['access', 'error', 'php_error'], true) ? get('log') : 'error';
            $lines = helper(['site-log', $s['DOMAIN'], $s['HOST'], $log, '200']);
            $tabs = '';
            foreach (['error' => 'Errori Apache', 'access' => 'Accessi', 'php_error' => 'Errori PHP'] as $k => $label) {
                $tabs .= '<a href="/sites/view?' . h($q) . '&log=' . $k . '#log"' . ($k === $log ? ' class="active"' : '') . '>' . h($label) . '</a>';
            }
            $f = ['fqdn' => $fqdn];
            $kind = sites_kind($s); $isProxy = sites_is_proxy($kind);
            $sp = $isProxy ? sites_spec($fqdn) : SITES_SPEC0;
            // Server collegati e loro stato; dopo «Prova i server» anche l'esito della prova
            $test = $_SESSION['site_test'][$fqdn] ?? null;
            unset($_SESSION['site_test']);
            $edit = $_SESSION['site_edit'][$fqdn] ?? null;   // modifica non riuscita
            unset($_SESSION['site_edit']);
            $srvBox = '';
            if ($isProxy) {
                $rows = $test ?? helper_rows(['site-ctl', $s['DOMAIN'], $s['HOST'], 'servers']);
                $tr = ''; $inUse = false;
                foreach ($rows as $i => $c) {
                    [$url, $weight, $st, $probe, $why] = $c + ['', '1', 'unknown', '-', '-'];
                    $lab = ['ok' => 'raggiungibile', 'down' => 'non raggiungibile', 'unknown' => $enabled ? 'stato non disponibile' : 'sito sospeso'][$st] ?? $st;
                    if ($kind === 'failover' && $st === 'ok') { $lab = $inUse ? 'pronto' : 'in uso'; $inUse = true; }
                    $tr .= '<tr><td>' . ($i + 1) . '</td><td><code>' . h($url) . '</code></td>' . ($kind === 'balancer' ? '<td class="num">' . h($weight) . '</td>' : '')
                        . '<td><span class="badge ' . (['ok' => 'ok', 'down' => 'bad'][$st] ?? 'off') . '">' . h($lab) . '</span></td>'
                        . ($test !== null ? '<td><span class="badge ' . ($probe === 'ok' ? 'ok' : 'bad') . '">' . ($probe === 'ok' ? 'riuscita' : 'non riuscita') . '</span> <small>' . h($why) . '</small></td>' : '') . '</tr>';
                }
                $rl = '';
                foreach ($sp['rules'] as $i => $x) $rl .= '<tr><td>' . ($i + 1) . '</td><td>' . h($x[0] === 'rewrite' ? 'Riscrivi percorso' : 'Reindirizza (' . $x[0] . ')') . '</td><td><code>' . h($x[1]) . '</code></td><td><code>' . h($x[2]) . '</code></td></tr>';
                $srvBox = '<section class="card" id="servers"><h2>Server collegati</h2>
<table><tr><th>Ordine</th><th>Indirizzo</th>' . ($kind === 'balancer' ? '<th class="num">Peso</th>' : '') . '<th>Stato</th>' . ($test !== null ? '<th>Prova</th>' : '') . '</tr>' . $tr . '</table>
<p class="muted">' . ($sp['check'] !== '' ? 'Controllo della pagina <code>' . h($sp['check']) . '</code> ogni ' . h($sp['every']) . ' secondi.'
                    : ($kind === 'reverse' ? 'Nessun controllo periodico: lo stato è quello dell\'ultima richiesta.' : 'Controllo del collegamento ogni ' . h($sp['every']) . ' secondi.'))
                    . ($kind === 'balancer' ? ($sp['sticky'] === 'yes' ? ' Ogni visitatore resta sullo stesso server.' : ' Ogni richiesta può andare a un server diverso.') : '') . '</p>'
                    . button_form('/sites/servers-test', $f, 'Prova i server', 'small')
                    . ($rl !== '' ? '<h2>Regole di rewrite</h2><table><tr><th>Ordine</th><th>Azione</th><th>Da</th><th>A</th></tr>' . $rl . '</table>' : '') . '</section>';
            }
            // Moduli PHP e Apache necessari al sito, con quelli mancanti
            $modPhp = $s['MODULES_PHP'] ?? ''; $modApache = $s['MODULES_APACHE'] ?? '';
            $chk = helper(['site-ctl', $s['DOMAIN'], $s['HOST'], 'modules-check']);
            if (!$chk['ok']) {
                $modBox = '<div class="flash error"><strong>Verifica dei moduli non riuscita.</strong><pre>' . h(trim($chk['err'] ?: $chk['out'])) . '</pre></div>';
            } else {
                // prima i moduli mancanti, poi quelli presenti
                $bad = ''; $good = ''; $nbad = 0;
                foreach (preg_split('/\R/', trim($chk['out'])) as $l) {
                    $c = explode("\t", $l);
                    if (count($c) < 6) continue;
                    [$type, $name, $state, $hint, , $why] = $c;
                    $why = implode(', ', array_map(fn($w) => SITES_MOD_WHY[$w] ?? $w, explode(',', $why)));
                    $label = ['ok' => 'attivo', 'nophp' => 'il sito non usa PHP', 'disabled' => 'presente ma non attivo', 'missing' => 'mancante'][$state] ?? $state;
                    $row = '<tr><td>' . h($type) . '</td><td><code>' . h($name) . '</code></td><td>' . h($why) . '</td><td>' . badge($state === 'ok', $label, $label)
                        . ($state !== 'ok' && $hint !== '-' ? '<br><small>' . h($hint) . '</small>' : '') . '</td></tr>';
                    if ($state === 'ok') $good .= $row; else { $bad .= $row; $nbad++; }
                }
                if ($bad . $good === '') $modBox = '<p>Nessun modulo necessario.</p>';
                else $modBox = ($nbad === 0 ? '<div class="flash ok"><strong>Tutti i moduli necessari sono attivi.</strong></div>'
                    : '<div class="flash warn"><strong>Moduli mancanti: ' . $nbad . '.</strong> ' . link_if('/system?tab=dashboard#modules', 'Attivali o installali da Sistema', '', '') . '</div>')
                    . '<table><tr><th>Tipo</th><th>Modulo</th><th>Serve per</th><th>Stato</th></tr>' . $bad . $good . '</table>';
            }
            // Account FTP del sito: se non ce ne sono, si può creare da qui
            $hasFtp = (server_info()['ftp'] ?? 'no') === 'yes';
            $ftpAcc = $hasFtp ? helper_rows(['ftp-user-list', $fqdn]) : [];
            $ftpBox = '';
            if ($hasFtp && !$ftpAcc) $ftpBox = only('/ftp/add', '
<section class="card" id="ftp"><h2>Utente FTP</h2>
<p class="muted">Il sito non ha ancora un utente FTP. Dopo la creazione si apre la scheda dell\'account.</p>
<form method="post" action="/ftp/add" data-busy>' . csrf_field() . '<input type="hidden" name="site" value="' . h($fqdn) . '"><input type="hidden" name="back" value="site">
<div class="row"><label>Nome utente <input name="username" value="' . h(sites_ftp_name($fqdn)) . '" pattern="[a-z0-9][a-z0-9._\-]{2,31}" required></label>
<label>Accesso <select name="access">' . implode('', array_map(fn($k, $l) => '<option value="' . h($k) . '">' . h($l) . '</option>', array_keys(FTP_ACCESS), FTP_ACCESS)) . '</select></label>
<label>Password (vuota = generata) <input type="password" name="password" minlength="10" autocomplete="new-password"></label></div>
<button class="btn primary">Crea utente FTP</button></form></section>');
            // .htaccess (un sito con inoltro non li usa)
            $hta = sites_htaccess($s);
            $htaBox = $kind !== 'web' ? '' : '
<section class="card" id="htaccess"><h2>File .htaccess</h2>
<p>' . badge($hta, 'letti', 'ignorati') . (($s['HTACCESS'] ?? '') === '' ? ' <small class="muted">(impostazione generale del server)</small>' : '') . '</p>
<p class="muted">Servono alle app che li usano per gli indirizzi, come WordPress, Laravel o Joomla. Se attivi, valgono riscritture,
reindirizzamenti, intestazioni, pagine di errore, cache, tipi di file e protezione con password. Per sicurezza le altre direttive
(per esempio <code>SetHandler</code> e <code>php_value</code>) vengono ignorate: i valori di PHP si cambiano in Sistema.</p>'
                . ($hta ? button_form('/sites/htaccess', ['fqdn' => $fqdn, 'on' => '0'], 'Disattiva .htaccess', 'warn', "Ignorare i file .htaccess di $fqdn? Le regole che contengono non varranno più.")
                        : button_form('/sites/htaccess', ['fqdn' => $fqdn, 'on' => '1'], 'Attiva .htaccess', 'primary')) . '
</section>';
            page($fqdn, '
<div class="grid2">
<section class="card"><h2>Dati</h2>
<dl>
<dt>Tipo</dt><dd>' . sites_kind_badge($s) . '</dd>
<dt>Stato</dt><dd>' . badge($enabled) . '</dd>
<dt>Indirizzi</dt><dd>' . h(trim($fqdn . ' ' . ($s['ALIASES'] ?? ''))) . '</dd>
<dt>Protocollo</dt><dd>' . match ($mode) {
                    'yes' => badge(true, 'HTTPS') . ' Let\'s Encrypt (rinnovo automatico)',
                    'self' => badge(true, 'HTTPS') . ' certificato autofirmato' . (($s['SSL_EXPIRES'] ?? '') !== '' ? ', scade il ' . h($s['SSL_EXPIRES']) : ''),
                    default => badge(false, '', 'solo HTTP'),
                } . '</dd>
<dt>PHP</dt><dd>' . (($s['PHP'] ?? 'no') === 'no' ? 'nessuno' : 'PHP ' . h($s['PHP'])) . '</dd>'
                . (($s['PROXY'] ?? '') !== '' ? '<dt>Inoltro</dt><dd><code>http://127.0.0.1:' . h($s['PROXY']) . '/</code></dd>' : '') . '
<dt>Database</dt><dd>' . (($s['DB'] ?? '') !== ''
    ? implode(' ', array_map(fn($d) => '<a href="/db/view?name=' . h(urlencode($d)) . '">' . h($d) . '</a>', explode(' ', $s['DB'])))
      . (in_array(substr(str_replace(['.', '-'], '_', $fqdn), 0, 64), explode(' ', $s['DB']), true)
          ? ' <small>(credenziali del database principale in ' . h($s['SITE_DIR'] . '/db-credentials.txt') . ')</small> '
            . button_form('/sites/db-credentials', ['fqdn' => $fqdn], 'Mostra credenziali', 'small') : '')
    : 'nessuno') . only('/db/add', ' · <a href="/db?site=' . h(urlencode($fqdn)) . '">nuovo database del sito</a>') . '</dd>
' . ($creds !== null ? '<dt id="db-credentials">Credenziali</dt><dd><pre class="log creds">' . h($creds) . '</pre>
<small class="muted">Contenuto di <code>db-credentials.txt</code>, mostrato solo ora: ricaricando la pagina sparisce. ·
<a href="/sites/view?' . h($q) . '">Nascondi</a></small></dd>' : '') . '
<dt>Cartella</dt><dd><code>' . h($s['SITE_DIR'] ?? '') . '/httpdocs</code></dd>
<dt>Radice</dt><dd><code>' . h(($s['DOCROOT'] ?? '') !== '' ? 'httpdocs/' . $s['DOCROOT'] : 'httpdocs') . '</code></dd>
<dt>Utente</dt><dd><code>' . h($s['USER'] ?? '') . '</code></dd>
<dt>Creato</dt><dd>' . h($s['CREATED'] ?? '') . ' <small>(aggiornato ' . h($s['UPDATED'] ?? '') . ')</small></dd>
</dl>
<p><a href="' . h(sites_url($s)) . '" target="_blank" rel="noopener">Apri il sito ↗</a>'
                . ' · <a href="/files/view?e=' . h(rawurlencode('site:' . $fqdn)) . '">File</a> · <a href="/files/view?e=' . h(rawurlencode('logs:' . $fqdn)) . '">File di log</a>'
                . ($hasFtp
                    ? ' · <a href="/ftp?site=' . h(urlencode($fqdn)) . '">Account FTP (' . count($ftpAcc) . ')</a>' : '') . '</p>'
                . ($ssl && can_do('/sites/cert') ? '<h3>Certificato HTTPS</h3>
<form method="post" action="/sites/cert" class="cert-dl">' . csrf_field() . '<input type="hidden" name="fqdn" value="' . h($fqdn) . '">
<label class="check"><input type="checkbox" name="key" value="1"> includi la chiave privata</label>
<button class="btn small">Scarica certificati (zip)</button></form>
<p class="muted">Copia del certificato ' . ($mode === 'yes' ? 'Let\'s Encrypt' : 'autofirmato') . ' usato dal sito: certificato, catena completa'
                    . ($mode === 'yes' ? ', certificati intermedi' : '') . ' e un file con scadenza e nomi coperti. La chiave privata
va scaricata solo se serve (per esempio per usare il certificato su un altro server) e conservata in modo sicuro.</p>' : '') . '
</section>' . only('/sites/update', '
<section class="card"><h2>Modifica</h2>
<form method="post" action="/sites/update" data-busy>' . csrf_field() . '<input type="hidden" name="fqdn" value="' . h($fqdn) . '">
' . sites_kind_fields($edit[0] ?? $kind, $s['PROXY'] ?? '', $edit[1] ?? $sp) . '
<div data-kinds="web"><label>PHP <select name="php">' . sites_php_options($s['PHP'] ?? 'no') . '</select></label></div>
<label>Alias aggiuntivi <input name="aliases" value="' . h($s['ALIASES_EXTRA'] ?? '') . '"></label>
' . sites_port_field($s['PORT'] ?? '') . '
<div data-kinds="web"><label>Radice dentro httpdocs (vuota = httpdocs) <input name="docroot" value="' . h($s['DOCROOT'] ?? '') . '" placeholder="es. public" pattern="[A-Za-z0-9._/\-]*"></label>
<label class="check"><input type="checkbox" name="db" value="1"' . (($s['DB'] ?? '') ? ' checked disabled' : '') . '> Database dedicato</label></div>
<button class="btn primary">Salva</button></form>
<div class="buttons">'
                . ($mode !== 'yes' && $le ? button_form('/sites/ssl', $f + ['mode' => 'le'], $mode === 'self' ? 'Passa a Let\'s Encrypt' : 'HTTPS con Let\'s Encrypt', '',
                    'Richiedere il certificato Let\'s Encrypt? Il DNS deve già puntare a questo server.') : '')
                . ($mode === 'no' ? button_form('/sites/ssl', $f + ['mode' => 'self'], 'HTTPS autofirmato', '') : '')
                . ($mode === 'self' ? button_form('/sites/ssl', $f + ['mode' => 'renew'], 'Rinnova certificato', '', 'Creare un nuovo certificato autofirmato? I browser chiederanno di nuovo di accettarlo.') : '')
                . ($ssl ? button_form('/sites/ssl', $f + ['mode' => 'off'], 'Disattiva HTTPS', 'warn', "Servire $fqdn solo in HTTP?") : '')
                . ($enabled ? button_form('/sites/disable', $f, 'Sospendi', 'warn', "Sospendere $fqdn?")
                            : button_form('/sites/enable', $f, 'Riattiva', 'primary')) . '</div>
<details class="danger-zone"><summary>Elimina sito</summary>
<form method="post" action="/sites/delete" data-confirm="Eliminare definitivamente ' . h($fqdn) . '?" data-busy>' . csrf_field() . '
<input type="hidden" name="fqdn" value="' . h($fqdn) . '">
<label class="check"><input type="checkbox" name="files" value="1"> Elimina anche i file e i log</label>
<label class="check"><input type="checkbox" name="db" value="1"> Elimina anche il database</label>
<button class="btn danger">Elimina</button></form></details>
</section>') . '</div>
' . $srvBox . $ftpBox . $htaBox . bk_card('site', $fqdn) . sc_card($s) . '
<section class="card" id="modules"><h2>Moduli necessari al sito</h2>
<p class="muted">I moduli Apache necessari alla configurazione del sito' . ($hta ? ' e al suo <code>.htaccess</code>' : '') . ' sono rilevati da soli. Se il sito ne usa altri, indicali qui sotto
(separati da spazio o virgola): vanno bene i nomi dei moduli (<code>mysqli</code>) e dei pacchetti (<code>php-mysql</code>).
I moduli PHP sono verificati sulla versione PHP del sito' . (($s['PHP'] ?? 'no') !== 'no' ? ' (' . h($s['PHP']) . ')' : '') . '.</p>
' . $modBox . only('/sites/modules', '
<form method="post" action="/sites/modules" data-busy>' . csrf_field() . '<input type="hidden" name="fqdn" value="' . h($fqdn) . '">
<div class="row"><label>Altri moduli PHP <input name="mod_php" value="' . h($modPhp) . '" placeholder="es. intl gd mysqli zip"></label>
<label>Altri moduli Apache <input name="mod_apache" value="' . h($modApache) . '" placeholder="es. rewrite headers expires"></label></div>
<button class="btn primary">Salva e verifica</button></form>') . '</section>
<section class="card" id="log"><h2>Log <small>(ultime 200 righe)</small></h2><nav class="tabs">' . $tabs . '</nav>
<pre class="log">' . h(trim($lines['ok'] ? $lines['out'] : $lines['err']) ?: '(nessuna riga)') . '</pre></section>' . asset_script('proxy.js'),
                ['Siti web' => '/sites', $fqdn => '']);
        },

        'POST /sites/update' => function () {
            $s = sites_current();
            $args = ['site-add', $s['DOMAIN'], $s['HOST']];
            $kind = sites_kind_post();
            $pa = sites_kind_args($kind, $s);
            if (($pa[0] ?? '') === 'error') { flash('error', $pa[1] . '.'); redirect('/sites/view?fqdn=' . urlencode($s['FQDN'])); }
            $args = array_merge($args, $pa);
            $al = sites_alias_args(post('aliases'));
            if ($al === ['error']) redirect('/sites/view?fqdn=' . urlencode($s['FQDN']));
            $args = array_merge($args, $al ?: ['--no-alias']);
            if ($kind === 'web' && post('db') === '1') $args[] = '--db';
            $root = $kind === 'web' ? sites_docroot_post() : ($s['DOCROOT'] ?? '');
            if ($root === null) { flash('error', 'Radice non valida: percorso dentro httpdocs, es. public.'); redirect('/sites/view?fqdn=' . urlencode($s['FQDN'])); }
            if ($root !== ($s['DOCROOT'] ?? '')) array_push($args, '--docroot', $root === '' ? '/' : $root);
            $port = sites_port_post();
            if ($port === null) { flash('error', 'Porta non ammessa.'); redirect('/sites/view?fqdn=' . urlencode($s['FQDN'])); }
            if ($port !== (($s['PORT'] ?? '') ?: '0')) array_push($args, '--port', $port);
            $sp = sites_is_proxy($kind) ? sites_spec_post($kind, sites_spec($s['FQDN'])['pins']) : null;
            // In caso di errore quanto scritto torna nel modulo
            if (!sites_apply('Aggiornamento di ' . $s['FQDN'], $args, $sp, $s['FQDN']) && $sp) $_SESSION['site_edit'] = [$s['FQDN'] => [$kind, $sp]];
            redirect('/sites/view?fqdn=' . urlencode($s['FQDN']));
        },
        // Certificati autofirmati dei server interni, da confermare guardando l'impronta
        'GET /sites/pins' => function () {
            $p = $_SESSION['site_pins'] ?? null;
            if (!$p) redirect('/sites');
            $rows = '';
            foreach ($p['pins'] as $c) $rows .= '<dt>' . h($c[0]) . '</dt><dd><code class="fp">' . h(implode(' ', str_split(strtoupper($c[1]), 4))) . '</code><br><small>'
                . h($c[2]) . ' · scade il ' . h($c[3]) . (isset($p['spec']['pins'][$c[0]]) ? ' · <b>diverso da quello accettato prima</b>' : '') . '</small></dd>';
            page('Conferma dei certificati', '<section class="card"><p>Questi server interni usano un certificato autofirmato. Controlla che l\'impronta SHA-256
sia quella del certificato installato sul server, poi accettala: da quel momento <b>' . h($p['fqdn']) . '</b> si collegherà solo a un server con lo stesso certificato.</p>
<dl>' . $rows . '</dl>
<p class="muted">Sul server interno: <code>openssl x509 -noout -fingerprint -sha256 -in certificato.pem</code></p>
<div class="buttons">' . button_form('/sites/pins', ['ok' => '1'], 'Accetta e salva', 'primary') . button_form('/sites/pins', ['ok' => '0'], 'Annulla') . '</div></section>', ['Siti web' => '/sites', 'Certificati' => '']);
        },
        'POST /sites/pins' => function () {
            $p = $_SESSION['site_pins'] ?? null;
            unset($_SESSION['site_pins']);
            if (!$p) redirect('/sites');
            $exists = is_file(cfg('sites_meta_dir', '/etc/server-setup/sites') . '/' . $p['fqdn'] . '.conf');
            $back = $exists ? '/sites/view?fqdn=' . urlencode($p['fqdn']) : '/sites';
            if (post('ok') !== '1') { flash('error', 'Certificati non accettati: nessuna modifica a ' . $p['fqdn'] . '.'); redirect($back); }
            foreach ($p['pins'] as $c) $p['spec']['pins'][$c[0]] = $c[1];
            $ok = sites_apply($p['label'], $p['args'], $p['spec'], $p['fqdn']);
            redirect($ok ? '/sites/view?fqdn=' . urlencode($p['fqdn']) : $back);
        },
        'POST /sites/servers-test' => function () {
            $s = sites_current();
            $r = helper(['site-ctl', $s['DOMAIN'], $s['HOST'], 'servers', '--test']);
            if (!$r['ok']) flash('error', 'Prova dei server non riuscita.', trim($r['err']));
            else $_SESSION['site_test'] = [$s['FQDN'] => array_map(fn($l) => explode("\t", $l), array_filter(preg_split('/\R/', trim($r['out'])), 'strlen'))];
            redirect('/sites/view?fqdn=' . urlencode($s['FQDN']) . '#servers');
        },
        'POST /sites/modules' => function () {
            $s = sites_current();
            $back = '/sites/view?fqdn=' . urlencode($s['FQDN']) . '#modules';
            $php = sites_modules_post('mod_php'); $apache = sites_modules_post('mod_apache');
            if ($php === null || $apache === null) {
                flash('error', 'Elenco di moduli non valido: nomi separati da spazio o virgola (lettere, numeri, . _ -), al massimo 60.');
                redirect($back);
            }
            run_action('Moduli richiesti da ' . $s['FQDN'], ['site-ctl', $s['DOMAIN'], $s['HOST'], 'modules', '--php', $php, '--apache', $apache]);
            redirect($back);
        },
        'POST /sites/htaccess' => function () {
            $s = sites_current();
            $on = post('on') === '1';
            run_action(($on ? 'Attivazione' : 'Disattivazione') . ' dei .htaccess di ' . $s['FQDN'], ['site-add', $s['DOMAIN'], $s['HOST'], $on ? '--htaccess' : '--no-htaccess']);
            redirect('/sites/view?fqdn=' . urlencode($s['FQDN']) . '#htaccess');
        },
        'POST /sites/ssl' => function () {
            $s = sites_current();
            $opt = ['le' => ['--ssl'], 'self' => ['--ssl-self'], 'renew' => ['--ssl-self', '--renew-cert'], 'off' => ['--no-ssl']][post('mode', 'le')] ?? null;
            if ($opt === null) { flash('error', 'Scelta non valida.'); redirect('/sites/view?fqdn=' . urlencode($s['FQDN'])); }
            $label = ['--ssl' => 'HTTPS Let\'s Encrypt', '--ssl-self' => 'HTTPS autofirmato', '--no-ssl' => 'Disattivazione HTTPS'][$opt[0]];
            run_action($label . ' per ' . $s['FQDN'], array_merge(['site-add', $s['DOMAIN'], $s['HOST']], $opt));
            redirect('/sites/view?fqdn=' . urlencode($s['FQDN']));
        },
        'POST /sites/enable' => function () {
            $s = sites_current();
            run_action('Riattivazione di ' . $s['FQDN'], ['site-ctl', $s['DOMAIN'], $s['HOST'], 'enable']);
            redirect('/sites/view?fqdn=' . urlencode($s['FQDN']));
        },
        'POST /sites/db-credentials' => function () {
            $s = sites_current();
            $r = helper(['site-ctl', $s['DOMAIN'], $s['HOST'], 'db-credentials']);
            audit('site-ctl ' . $s['FQDN'], 'db-credentials', $r['ok']);
            if (!$r['ok']) {
                flash('error', 'Credenziali del database di ' . $s['FQDN'] . ': non disponibili.', trim($r['err'] . "\n" . $r['out']));
                redirect('/sites/view?fqdn=' . urlencode($s['FQDN']));
            }
            $_SESSION['site_creds'] = [$s['FQDN'] => rtrim($r['out'])];
            redirect('/sites/view?fqdn=' . urlencode($s['FQDN']) . '#db-credentials');
        },
        'POST /sites/cert' => function () {
            $s = sites_current();
            $key = post('key') === '1';
            $args = ['site-ctl', $s['DOMAIN'], $s['HOST'], 'cert-export'];
            if ($key) $args[] = '--key';
            $r = helper($args);
            $zip = $r['ok'] ? base64_decode(trim($r['out']), true) : false;
            $ok = is_string($zip) && str_starts_with($zip, "PK\x03\x04");
            audit('site-ctl ' . $s['FQDN'], 'cert-export' . ($key ? ' --key' : ''), $ok);
            if (!$ok) {
                flash('error', 'Download dei certificati di ' . $s['FQDN'] . ': non riuscito.', trim($r['err'] . "\n" . ($r['ok'] ? '' : $r['out'])));
                redirect('/sites/view?fqdn=' . urlencode($s['FQDN']));
            }
            header('Content-Type: application/zip');
            header('Content-Disposition: attachment; filename="' . $s['FQDN'] . '-certificati-' . date('Y-m-d') . '.zip"');
            header('Content-Length: ' . strlen($zip));
            header('Cache-Control: no-store');
            echo $zip;
            exit;
        },
        'POST /sites/disable' => function () {
            $s = sites_current();
            run_action('Sospensione di ' . $s['FQDN'], ['site-ctl', $s['DOMAIN'], $s['HOST'], 'disable']);
            redirect('/sites/view?fqdn=' . urlencode($s['FQDN']));
        },
        'POST /sites/delete' => function () {
            $s = sites_current();
            $args = ['site-ctl', $s['DOMAIN'], $s['HOST'], 'delete'];
            if (post('files') === '1') $args[] = '--delete-files';
            if (post('db') === '1') $args[] = '--drop-db';
            $ok = run_action('Eliminazione di ' . $s['FQDN'], $args);
            redirect($ok ? '/sites' : '/sites/view?fqdn=' . urlencode($s['FQDN']));
        },
    ],
];
