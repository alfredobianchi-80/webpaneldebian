<?php
/** Modulo: zone e record del server DNS PowerDNS (dns-admin.sh) */
declare(strict_types=1);

const DNS_TYPES = ['A', 'AAAA', 'CNAME', 'MX', 'TXT', 'SRV', 'CAA', 'NS'];
const RE_RNAME = '/^(@|\*|(\*\.)?[a-z0-9_]([a-z0-9_-]{0,62})(\.[a-z0-9_]([a-z0-9_-]{0,62}))*)$/';

function dns_zones(): array {
    $out = [];
    foreach (helper_rows(['dns', 'zone-list']) as $r) {
        $out[$r[0]] = ['name' => $r[0], 'records' => $r[1] ?? '0', 'dnssec' => ($r[2] ?? 'no') === 'yes',
                       'kind' => $r[3] ?? '', 'serial' => $r[4] ?? ''];
    }
    return $out;
}
function dns_zone_param(): string {
    $z = strtolower(trim((string)($_POST['z'] ?? $_GET['z'] ?? '')));
    if (!preg_match(RE_DOMAIN, $z)) { flash('error', 'Zona non valida.'); redirect('/dns'); }
    return $z;
}
function dns_back(string $z = ''): never { redirect($z !== '' ? '/dns/zone?z=' . urlencode($z) : '/dns'); }
function dns_ttl(): string {
    $t = post('ttl');
    return preg_match('/^[0-9]{2,7}$/', $t) ? $t : '';
}
/** Domini di siti e posta che non hanno ancora una zona */
function dns_candidates(array $zones): array {
    $doms = [];
    if (function_exists('sites_all')) foreach (sites_all() as $s) if (!empty($s['DOMAIN'])) $doms[$s['DOMAIN']] = 'sito';
    if ((server_info()['mail'] ?? 'no') === 'yes') {
        foreach (helper_rows(['mail-domain-list']) as $r) $doms[$r[0]] = isset($doms[$r[0]]) ? 'sito e posta' : 'posta';
    }
    ksort($doms);
    return array_diff_key($doms, $zones);
}
function dns_help(): string {
    return '<p class="muted">Esempi di contenuto: <code>A 203.0.113.10</code> · <code>CNAME www</code> (senza punti = nome della zona) · '
        . '<code>MX 10 mail.esempio.it</code> · <code>TXT v=spf1 mx -all</code> · <code>SRV 10 5 5060 sip.esempio.it</code> · '
        . '<code>CAA 0 issue letsencrypt.org</code> · <code>NS</code> su un nome per delegare un sottodominio.</p>';
}

return [
    'id' => 'dns', 'title' => 'DNS', 'path' => '/dns', 'order' => 40,
    'enabled' => fn() => (server_info()['dns'] ?? 'no') === 'yes',
    'access' => [
        'GET /dns' => 'dns.view', 'POST /dns/add' => 'dns.manage', 'GET /dns/zone' => 'dns.view', 'POST /dns/record-add' => 'dns.manage',
        'POST /dns/record-edit' => 'dns.manage', 'POST /dns/record-del' => 'dns.manage', 'POST /dns/sync' => 'dns.manage',
        'POST /dns/check' => 'dns.view', 'POST /dns/dnssec' => 'dns.manage', 'POST /dns/del' => 'dns.manage',
    ],
    'routes' => [
        'GET /dns' => function () {
            $info = server_info();
            $zones = dns_zones();
            $rows = '';
            foreach ($zones as $z) {
                $rows .= '<tr><td><a href="/dns/zone?z=' . h(urlencode($z['name'])) . '"><b>' . h($z['name']) . '</b></a></td>'
                    . '<td>' . h($z['records']) . '</td><td>' . ($z['dnssec'] ? '<span class="badge ok">firmata</span>' : '<span class="muted">no</span>') . '</td>'
                    . '<td><code>' . h($z['serial']) . '</code></td>' . bk_col('dns', $z['name']) . '</tr>';
            }
            if ($rows === '') $rows = '<tr><td colspan="5" class="muted">Nessuna zona.</td></tr>';
            $cand = '';
            foreach (dns_candidates($zones) as $d => $what) {
                $cand .= '<tr><td>' . h($d) . ' <small class="muted">(' . h($what) . ')</small></td><td class="actions">'
                    . button_form('/dns/add', ['z' => $d, 'ip' => '', 'empty' => '0'], 'Crea zona', 'small primary') . '</td></tr>';
            }
            $ns = array_filter(explode(' ', $info['dns_ns'] ?? ''));
            page('DNS', '
<div class="grid2 wide-left">
<section class="card"><h2>Zone</h2>
<table><tr><th>Zona</th><th>Record</th><th>DNSSEC</th><th>Seriale</th>' . bk_col_head() . '</tr>' . $rows . '</table>'
                . ($cand !== '' && can_do('/dns/add') ? '<h2>Domini senza zona</h2><table>' . $cand . '</table>' : '') . '</section>
<section class="card">' . only('/dns/add', '<h2>Nuova zona</h2>
<form method="post" action="/dns/add" data-busy>' . csrf_field() . '
<label>Dominio <input name="z" required placeholder="esempio.it"></label>
<label>IP per i record A <input name="ip" placeholder="' . h($info['dns_ip'] ?? '') . '"></label>
<label class="check"><input type="checkbox" name="empty" value="1"> Zona vuota (solo SOA e NS)</label>
<p class="muted">Senza «zona vuota» vengono creati anche i record per i siti, la posta (MX, SPF, DMARC, DKIM) e l\'FTP del dominio.</p>
<button class="btn primary">Crea zona</button></form>') . '
<h2>Delega presso il registrar</h2>
<dl><dt>Nameserver</dt><dd>' . ($ns ? implode('<br>', array_map(fn($n) => '<code>' . h($n) . '</code>', $ns)) : '<span class="muted">DNS_NS non impostato</span>') . '</dd>
<dt>Questo server</dt><dd><code>' . h($info['dns_ip'] ?? '') . '</code>' . ($ns ? ' (' . h($ns[0]) . ')' : '') . '</dd>
<dt>Secondari</dt><dd>' . (($info['dns_secondary'] ?? '') !== '' ? '<code>' . h($info['dns_secondary']) . '</code>' : '<span class="muted">nessuno</span>') . '</dd></dl>
<p class="muted">Se un nameserver è dentro il dominio stesso (es. ns1.esempio.it per esempio.it), al registrar serve anche il suo IP (record «glue»).</p>
</section></div>');
        },

        'POST /dns/add' => function () {
            $z = dns_zone_param();
            $ip = post('ip');
            if ($ip !== '' && !filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4)) { flash('error', 'IP non valido.'); dns_back(); }
            if (!run_action("Creazione zona $z", ['dns', 'zone-add', $z, $ip !== '' ? $ip : '-', post('empty') === '1' ? 'yes' : 'no'])) dns_back();
            dns_back($z);
        },

        'GET /dns/zone' => function () {
            $z = dns_zone_param();
            $zones = dns_zones();
            if (!isset($zones[$z])) { flash('error', "La zona $z non esiste."); dns_back(); }
            $zone = $zones[$z];
            $rows = '';
            foreach (helper_rows(['dns', 'record-list', $z]) as $r) {
                [$id, $name, $type, $ttl, $content] = $r + [4 => ''];
                $fixed = $type === 'SOA' || ($type === 'NS' && $name === '@');
                $rows .= '<tr><td><b>' . h($name) . '</b></td><td><span class="badge">' . h($type) . '</span></td><td>' . h($ttl) . '</td>'
                    . '<td class="wrap"><code>' . h($content) . '</code></td><td class="actions">'
                    . ($fixed ? '<small class="muted">automatico</small>' :
                        only('/dns/record-edit', '<details class="inline-details"><summary class="btn small">Modifica</summary>'
                        . '<form method="post" action="/dns/record-edit" data-busy>' . csrf_field()
                        . '<input type="hidden" name="z" value="' . h($z) . '"><input type="hidden" name="id" value="' . h($id) . '">'
                        . '<input name="content" value="' . h($content) . '" required>'
                        . '<input name="ttl" class="num" value="' . h($ttl) . '" inputmode="numeric">'
                        . '<button class="btn small primary">Salva</button></form></details>')
                        . button_form('/dns/record-del', ['z' => $z, 'id' => $id], 'Elimina', 'small danger', "Eliminare $name $type?"))
                    . '</td></tr>';
            }
            $opts = implode('', array_map(fn($t) => '<option>' . $t . '</option>', DNS_TYPES));
            $f = ['z' => $z];
            $ds = $zone['dnssec'] ? helper(['dns', 'ds', $z]) : null;
            $export = helper(['dns', 'zone-export', $z]);
            page($z, '
<section class="card"><h2>Record <small>(seriale ' . h($zone['serial']) . ')</small></h2>
<table class="records"><tr><th>Nome</th><th>Tipo</th><th>TTL</th><th>Contenuto</th><th></th></tr>' . $rows . '</table>
<div class="buttons">'
                . button_form('/dns/sync', $f, 'Aggiungi record per siti e posta', '')
                . button_form('/dns/check', $f, 'Controlla zona', '') . '</div></section>
<div class="grid2">' . only('/dns/record-add', '
<section class="card"><h2>Nuovo record</h2>
<form method="post" action="/dns/record-add" data-busy>' . csrf_field() . '<input type="hidden" name="z" value="' . h($z) . '">
<div class="row"><label>Nome <input name="name" required placeholder="@ oppure www"></label>
<label>Tipo <select name="type">' . $opts . '</select></label>
<label>TTL <input name="ttl" inputmode="numeric" placeholder="3600"></label></div>
<label>Contenuto <input name="content" required></label>
' . dns_help() . '
<button class="btn primary">Aggiungi</button></form></section>') . '
<section class="card"><h2>DNSSEC</h2>'
                . ($zone['dnssec']
                    ? '<p><span class="badge ok">zona firmata</span></p><p>Record DS da inserire presso il registrar:</p><pre class="log">'
                        . h(trim($ds['out'] ?? '')) . '</pre>'
                        . button_form('/dns/dnssec', $f + ['on' => '0'], 'Disattiva DNSSEC', 'warn', 'Hai già tolto il record DS presso il registrar? Altrimenti il dominio smette di funzionare.')
                    : '<p class="muted">La firma protegge le risposte da falsificazioni. Dopo l\'attivazione va inserito il record DS presso il registrar.</p>'
                        . button_form('/dns/dnssec', $f + ['on' => '1'], 'Attiva DNSSEC', 'primary', "Firmare la zona $z?")) . '
<details><summary>File di zona</summary><pre class="log">' . h(trim($export['out'])) . '</pre></details>' . only('/dns/del', '
<details class="danger-zone"><summary>Elimina zona</summary>
<form method="post" action="/dns/del" data-confirm="Eliminare la zona ' . h($z) . ' con tutti i record?" data-busy>' . csrf_field()
                . '<input type="hidden" name="z" value="' . h($z) . '"><p class="muted">Il dominio smetterà di risolvere finché punta a questo server.</p>'
                . '<button class="btn danger">Elimina ' . h($z) . '</button></form></details>') . '
</section></div>' . bk_card('dns', $z), ['DNS' => '/dns', $z => '']);
        },

        'POST /dns/record-add' => function () {
            $z = dns_zone_param();
            $name = strtolower(post('name')); $type = strtoupper(post('type')); $content = post('content');
            if (!preg_match(RE_RNAME, $name) || !in_array($type, DNS_TYPES, true) || $content === '' || strlen($content) > 4000
                || preg_match('/[\x00-\x1f]/', $content) || str_starts_with($content, '--')) {
                flash('error', 'Nome, tipo o contenuto non validi.'); dns_back($z);
            }
            $args = ['dns', 'record-add', $z, $name, $type, $content];
            if (($t = dns_ttl()) !== '') $args[] = $t;
            run_action("Record $name $type", $args);
            dns_back($z);
        },
        'POST /dns/record-edit' => function () {
            $z = dns_zone_param(); $id = post('id'); $content = post('content');
            if (!preg_match('/^[0-9]{1,10}$/', $id) || $content === '' || preg_match('/[\x00-\x1f]/', $content) || str_starts_with($content, '--')) {
                flash('error', 'Dati non validi.'); dns_back($z);
            }
            $args = ['dns', 'record-edit', $z, $id, $content];
            if (($t = dns_ttl()) !== '') $args[] = $t;
            run_action('Modifica record', $args);
            dns_back($z);
        },
        'POST /dns/record-del' => function () {
            $z = dns_zone_param(); $id = post('id');
            if (preg_match('/^[0-9]{1,10}$/', $id)) run_action('Eliminazione record', ['dns', 'record-del', $z, $id]);
            dns_back($z);
        },
        'POST /dns/sync' => function () {
            $z = dns_zone_param();
            run_action("Record per siti e posta in $z", ['dns', 'zone-sync', $z]);
            dns_back($z);
        },
        'POST /dns/check' => function () {
            $z = dns_zone_param();
            run_action("Controllo della zona $z", ['dns', 'zone-check', $z]);
            dns_back($z);
        },
        'POST /dns/dnssec' => function () {
            $z = dns_zone_param();
            $on = post('on') === '1';
            run_action(($on ? 'Attivazione' : 'Disattivazione') . " DNSSEC per $z", ['dns', $on ? 'dnssec-on' : 'dnssec-off', $z]);
            dns_back($z);
        },
        'POST /dns/del' => function () {
            $z = dns_zone_param();
            if (!run_action("Eliminazione zona $z", ['dns', 'zone-del', $z])) dns_back($z);
            dns_back();
        },
    ],
];
