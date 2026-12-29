<?php
/**
 * Modulo: file dei siti, delle app Docker e dei percorsi FTP (file-admin.sh)
 *
 * Ogni pagina lavora su un elemento (site:, logs:, docker:, ftp:) e su percorsi relativi
 * alla sua cartella. I nomi possono contenere qualsiasi byte: nelle pagine
 * viaggiano codificati con rawurlencode, verso l'helper in base64.
 */
declare(strict_types=1);

const FM_MAX_ROWS = 5000;
// Archivi che si possono decomprimere (stesso elenco in archive_format, lib/files-box.sh)
const FM_ARCHIVES = ['zip', 'tar', 'tar.gz', 'tgz', 'tar.bz2', 'tbz2', 'tar.xz', 'txz', 'tar.zst', 'tzst', 'gz', 'bz2', 'xz', 'zst'];
const FM_CHUNK = 16777216;   // blocchi di caricamento: sotto upload_max_filesize (64 MB)

/**
 * Unico punto in cui si decide se l'utente può usare un elemento. Oggi i diritti valgono
 * per tutti gli elementi (li controlla app/perms.php); qui andrebbero limiti per elemento.
 */
function fm_allowed(string $el): bool { return current_user() !== null && $el !== ''; }

/**
 * Elementi disponibili: id => ['id','kind','name','path','users','state'].
 * Per i percorsi FTP: users = account che li usano, state = ok, ro, missing,
 * covered oppure =<elemento> se è la cartella di un sito o di un'app.
 */
function fm_elements(): array {
    static $out = null;
    if ($out !== null) return $out;
    $out = [];
    foreach (helper_rows(['files', 'elements']) as $r) {
        [$kind, $name] = explode(':', $r[0], 2) + [1 => ''];
        if (fm_allowed($r[0])) $out[$r[0]] = ['id' => $r[0], 'kind' => $kind, 'name' => $kind === 'ftp' ? ($r[1] ?? '') : $name,
            'path' => $r[1] ?? '', 'users' => $r[2] ?? '', 'state' => $r[3] ?? 'ok'];
    }
    return $out;
}

/** Indirizzo della cartella di un percorso FTP; '' se non si può aprire */
function fm_ftp_url(array $el): string {
    return match (true) {
        str_starts_with($el['state'], '=') => fm_url(substr($el['state'], 1)),
        in_array($el['state'], ['ok', 'ro'], true) => fm_url($el['id']),
        default => '',
    };
}
function fm_ftp_url_for(string $path): string {
    foreach (fm_elements() as $el) if ($el['kind'] === 'ftp' && $el['path'] === $path) return fm_ftp_url($el);
    return '';
}

/** Argomenti per l'helper: base64 di stringhe chiuse da NUL, su una riga */
function fm_stdin(array $args): string {
    return base64_encode(implode('', array_map(fn($a) => $a . "\0", array_map('strval', $args)))) . "\n";
}
function fm_run(string $cmd, string $el, array $args): array { return helper(['files', $cmd, $el], fm_stdin($args)); }
function fm_err(array $r): string {
    $e = trim($r['err'] !== '' ? $r['err'] : ($r['out'] ?? ''));
    return $e === '' ? 'Operazione non riuscita' : ucfirst(preg_replace('/^(ERRORE:|\[ERR \])\s*/', '', $e));
}
function fm_audit(string $what, array $e, string $dir, array $names, bool $ok): void {
    $l = implode(', ', array_slice($names, 0, 10)) . (count($names) > 10 ? ' e altri ' . (count($names) - 10) : '');
    audit("file $what", mb_scrub($e['id'] . ($e['kind'] === 'ftp' ? ' ' . $e['name'] : '') . " /$dir: $l", 'UTF-8'), $ok);
}

/** Elemento dalla richiesta, già controllato */
function fm_el(): array {
    $el = (string)($_POST['e'] ?? $_GET['e'] ?? '');
    if (!preg_match('/^(site|logs|docker|ftp):([a-z0-9][a-z0-9._-]{0,252})$/', $el, $m) || !fm_allowed($el)) {
        flash('error', 'Elemento non trovato.'); redirect('/files');
    }
    if ($m[1] === 'ftp') {
        // Il nome è il percorso; per i singoli blocchi di un caricamento non serve
        $f = post('op') === 'chunk' ? ['path' => '', 'state' => 'ok'] : (fm_elements()[$el] ?? null);
        if ($f === null || !in_array($f['state'], ['ok', 'ro'], true)) { flash('error', 'Percorso FTP non trovato o non apribile da qui.'); redirect('/files'); }
        return ['id' => $el, 'kind' => 'ftp', 'name' => $f['path'], 'ro' => $f['state'] === 'ro'];
    }
    return ['id' => $el, 'kind' => $m[1], 'name' => $m[2], 'ro' => $m[1] === 'logs'];
}
/** Percorso dalla richiesta (senza trim: gli spazi fanno parte dei nomi) */
function fm_dir(string $k = 'p'): string {
    // Nei moduli il percorso è codificato: un nome con a capo o non UTF-8 non sopravvivrebbe
    $v = isset($_POST[$k]) ? (is_string($_POST[$k]) ? rawurldecode($_POST[$k]) : '') : ($_GET[$k] ?? '');
    return is_string($v) ? trim($v, '/') : '';
}
/** Nomi selezionati: un solo campo JSON con i nomi codificati (PHP scarta i campi oltre 1000) */
function fm_sel(): array {
    $l = json_decode((string)($_POST['sel'] ?? ''), true);
    if (!is_array($l)) return [];
    return array_values(array_filter(array_map(fn($n) => is_string($n) ? rawurldecode($n) : '', $l), fn($n) => $n !== ''));
}
function fm_url(string $el, string $dir = '', array $more = []): string {
    $u = '/files/view?e=' . rawurlencode($el);
    if ($dir !== '') $u .= '&p=' . rawurlencode($dir);
    foreach ($more as $k => $v) $u .= '&' . $k . '=' . rawurlencode($v);
    return $u;
}
function fm_join(string $dir, string $name): string { return $dir === '' ? $name : $dir . '/' . $name; }
function fm_user(int $id): string {
    static $c = [];
    return $c[$id] ??= (posix_getpwuid($id)['name'] ?? (string)$id);
}
function fm_group(int $id): string {
    static $c = [];
    return $c[$id] ??= (posix_getgrgid($id)['name'] ?? (string)$id);
}
function fm_title(array $e): string {
    return match ($e['kind']) { 'logs' => 'Log di ' . $e['name'], 'docker' => 'File dell\'app ' . $e['name'], 'ftp' => 'File del percorso FTP', default => 'File di ' . $e['name'] };
}
/** Collegamenti dalla radice dell'elemento alla cartella corrente */
function fm_crumbs(array $e, string $dir): string {
    $html = '<nav class="crumbs"><a href="/files">File</a> / <a href="' . h(fm_url($e['id'])) . '">' . h($e['name'])
        . ($e['kind'] === 'logs' ? ' (log)' : '') . '</a>';
    $p = '';
    foreach ($dir === '' ? [] : explode('/', $dir) as $part) {
        $p = fm_join($p, $part);
        $html .= ' / <a href="' . h(fm_url($e['id'], $p)) . '">' . h($part) . '</a>';
    }
    return $html . '</nav>';
}

/** Contenuto di una cartella; null in caso di errore (messaggio in $err) */
function fm_list(string $el, string $dir, string $search, ?string &$err, bool &$more): ?array {
    $r = fm_run('list', $el, [$dir, (string)(FM_MAX_ROWS + 1), $search]);
    if (!$r['ok']) { $err = fm_err($r); return null; }
    $f = explode("\0", $r['out']);
    $out = [];
    for ($i = 0; $i + 8 < count($f); $i += 9) {
        $name = $f[$i];
        $link = $f[$i + 1] === 'l';
        $isDir = $f[$i + 2] === 'd';
        $ext = strtolower(pathinfo($name, PATHINFO_EXTENSION));
        $out[] = ['name' => $name, 'link' => $link, 'dir' => $isDir, 'file' => $f[$i + 2] === 'f', 'size' => (int)$f[$i + 3],
            'mtime' => (int)$f[$i + 4], 'perm' => str_pad($f[$i + 5], 3, '0', STR_PAD_LEFT), 'user' => fm_user((int)$f[$i + 6]),
            'group' => fm_group((int)$f[$i + 7]), 'target' => $f[$i + 8],
            'type' => $link ? 'collegamento' : ($isDir ? 'cartella' : ($ext !== '' && $ext !== strtolower(ltrim($name, '.')) && strlen($ext) <= 10 ? $ext : 'file'))];
    }
    $more = count($out) > FM_MAX_ROWS;
    $out = array_slice($out, 0, FM_MAX_ROWS);
    usort($out, fn($a, $b) => ($b['dir'] <=> $a['dir']) ?: strnatcasecmp($a['name'], $b['name']));
    return $out;
}

/** Risposta per le richieste di files.js */
function fm_json(array $d): never {
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store');
    echo json_encode($d, JSON_UNESCAPED_UNICODE | JSON_INVALID_UTF8_SUBSTITUTE);
    exit;
}
function fm_send_headers(string $name, ?int $size): void {
    $ascii = preg_replace('/[^A-Za-z0-9._ -]/', '_', $name);
    // Sempre come allegato: un file HTML del sito non deve aprirsi con l'indirizzo del pannello
    header('Content-Type: application/octet-stream');
    header('Content-Disposition: attachment; filename="' . $ascii . '"; filename*=UTF-8\'\'' . rawurlencode($name));
    header('Cache-Control: no-store');
    header('X-Accel-Buffering: no');
    if ($size !== null) header('Content-Length: ' . $size);
}

/** Scarica un file, oppure uno zip con più elementi o cartelle */
function fm_download(array $e, string $dir, array $names, bool $zip): never {
    $s = $zip ? helper_stream(['files', 'zip', $e['id']], fm_stdin(array_merge([$dir], $names)))
              : helper_stream(['files', 'get', $e['id']], fm_stdin([$dir, $names[0]]));
    if (!$s['ok']) {
        fm_audit('download', $e, $dir, $names, false);
        flash('error', 'Download non riuscito.', fm_err($s));
        redirect(fm_url($e['id'], $dir));
    }
    fm_audit('download', $e, $dir, $names, true);
    if ($zip) {
        $base = count($names) === 1 ? $names[0] : basename($dir === '' ? $e['name'] : $dir);
        fm_send_headers($base . '-' . date('Y-m-d') . '.zip', null);
    } else {
        fm_send_headers($names[0], (int)$s['first']);
    }
    helper_stream_send($s);
    exit;
}

/** Nome di un file dalla richiesta, codificato come i percorsi */
function fm_name(): string { return isset($_POST['n']) ? rawurldecode((string)$_POST['n']) : (is_string($_GET['n'] ?? '') ? ($_GET['n'] ?? '') : ''); }
/**
 * File di testo per l'editor (editor.js): testo in UTF-8 e ciò che serve per risalvarlo uguale.
 * enc = latin1 se i byte non sono UTF-8 valido (ISO-8859-1: ogni byte ha un carattere, non si perde nulla).
 */
function fm_text(array $e, string $dir, string $name): array {
    $r = fm_run('read', $e['id'], [$dir, $name]);
    if (!$r['ok']) return ['ok' => false, 'msg' => fm_err($r)];
    [$head, $text] = explode("\n", $r['out'], 2) + [1 => ''];
    [$size, $mtime, $sha, $mode] = explode("\t", $head) + ['', '', '', 'ro'];
    $bom = str_starts_with($text, "\u{FEFF}");
    if ($bom) $text = substr($text, 3);
    $enc = mb_check_encoding($text, 'UTF-8') ? 'utf8' : 'latin1';
    if ($enc === 'latin1') $text = mb_convert_encoding($text, 'UTF-8', 'ISO-8859-1');
    $crlf = substr_count($text, "\r\n"); $lf = substr_count($text, "\n") - $crlf; $cr = substr_count($text, "\r") - $crlf;
    return ['ok' => true, 'text' => $text, 'sha' => $sha, 'size' => (int)$size, 'mtime' => date('d/m/Y H:i', (int)$mtime),
        'rw' => $mode === 'rw' && can('files.manage') && !$e['ro'], 'bom' => $bom, 'enc' => $enc,
        'eol' => $cr > $crlf + $lf ? 'cr' : ($crlf > $lf ? 'crlf' : 'lf'), 'mixed' => ($crlf > 0) + ($lf > 0) + ($cr > 0) > 1];
}
/** Riquadro dell'editor: nascosto nella pagina della cartella, a tutta pagina nella scheda separata */
function fm_editor(array $e, string $dir, string $name = ''): string {
    $own = $name !== '';
    return '<link rel="stylesheet" href="/assets/codemirror/codemirror.css?v=' . h(panel_version()) . '"><section class="card fm-editor' . ($own ? ' fm-own' : '') . '" id="fm-editor"'
        . ($own ? '' : ' hidden') . ' data-e="' . h($e['id']) . '" data-p="' . h(rawurlencode($dir)) . '" data-n="' . h(rawurlencode($name)) . '" data-back="' . h(fm_url($e['id'], $dir)) . '">'
        . csrf_field() . '<div class="fm-ed-bar"><h3 class="fm-ed-name"></h3><span class="fm-sep"></span>'
        . ($own ? '' : '<button type="button" class="btn" data-ed="detach" title="Apre il file in una nuova scheda del browser">Disancora</button>')
        . '<button type="button" class="btn" data-ed="close">Chiudi</button>'
        . only('/files/save', '<button type="button" class="btn primary" data-ed="save">Salva</button>') . '</div>
<div class="fm-ed-msg" role="status" hidden></div><div class="fm-ed-box"></div><p class="fm-ed-info muted"></p></section>'
        . asset_script('codemirror/codemirror.js') . asset_script('editor.js');
}

/** Finestra a comparsa della barra delle azioni */
function fm_panel(string $id, string $title, string $body): string {
    return '<div class="fm-panel subpanel" id="' . $id . '" hidden><h3>' . $title . '</h3>' . $body . '</div>';
}

return [
    'id' => 'files', 'title' => 'File', 'path' => '/files', 'order' => 37,
    'access' => [
        'GET /files' => 'files.view', 'GET /files/view' => 'files.view', 'GET /files/dirs' => 'files.view', 'GET /files/sizes' => 'files.view', 'GET /files/get' => 'files.download',
        'GET /files/edit' => 'files.download', 'GET /files/text' => 'files.download', 'POST /files/save' => 'files.manage', 'POST /files/unpack' => 'files.manage',
        'POST /files/download' => 'files.download', 'POST /files/mkdir' => 'files.manage', 'POST /files/rename' => 'files.manage',
        'POST /files/move' => 'files.manage', 'POST /files/delete' => 'files.manage', 'POST /files/upload' => 'files.manage',
    ],
    'routes' => [
        // ------------------------------------------------------- elementi ----
        'GET /files' => function () {
            $rows = '';
            $els = fm_elements();
            foreach ($els as $el) {
                $site = $el['kind'] === 'site'; $ftp = $el['kind'] === 'ftp';
                $url = $ftp ? fm_ftp_url($el) : fm_url($el['id']);
                $note = $ftp ? match (true) {
                    $el['state'] === 'missing' => 'cartella mancante',
                    $el['state'] === 'covered' => 'contiene siti, app o parti riservate: apri i singoli elementi',
                    $el['state'] === 'ro' => 'dentro i log di un sito: sola lettura',
                    str_starts_with($el['state'], '=site:') => 'è la cartella del sito ' . substr($el['state'], 6),
                    str_starts_with($el['state'], '=logs:') => 'sono i log del sito ' . substr($el['state'], 6),
                    str_starts_with($el['state'], '=docker:') => 'è la cartella dell\'app ' . substr($el['state'], 8),
                    default => '',
                } : '';
                $users = [];
                foreach ($ftp ? array_filter(explode(', ', $el['users'])) : [] as $u) {
                    [$n, $m] = explode(' ', $u, 2) + [1 => ''];
                    $users[] = '<a href="/ftp/account?u=' . h(rawurlencode($n)) . '">' . h($n) . '</a> ' . h($m === '(ro)' ? '(sola lettura)' : '(lettura e modifica)');
                }
                $rows .= '<tr' . filter_row(['nome' => trim($el['name'] . ' ' . $el['users']), 'tipo' => $el['kind']]) . '><td>'
                    . ($url !== '' ? '<a href="' . h($url) . '"><b>' . h($el['name']) . '</b></a>' : '<b>' . h($el['name']) . '</b>')
                    . ($users ? '<br><small>account: ' . implode(', ', $users) . '</small>' : '') . ($note !== '' ? '<br><small class="muted">' . h($note) . '</small>' : '') . '</td>'
                    . '<td>' . ($site ? 'sito web' : ($ftp ? 'percorso FTP' : 'app Docker')) . '</td><td>' . ($ftp ? '' : '<code>' . h($el['path']) . '</code>') . '</td><td class="actions">'
                    . ($url !== '' ? '<a class="btn small" href="' . h($url) . '">Apri</a>' : '')
                    . ($site ? '<a class="btn small" href="' . h(fm_url('logs:' . $el['name'])) . '">Log</a>' : '') . '</td></tr>';
            }
            page('File', '<section class="card">' . ($els ? filter_bar('fm-elements', [
                ['key' => 'nome', 'label' => 'Nome', 'type' => 'text', 'placeholder' => 'es. www, gitea, /srv'],
                ['key' => 'tipo', 'label' => 'Tipo', 'type' => 'multi', 'options' => ['site' => 'sito web', 'docker' => 'app Docker', 'ftp' => 'percorso FTP']],
            ]) : '') . '<table id="fm-elements"><tr><th>Elemento</th><th>Tipo</th><th>Cartella</th><th></th></tr>'
                . ($rows ?: '<tr><td colspan="4" class="muted">Nessun sito, app Docker o percorso FTP.</td></tr>') . '</table>
<p class="muted">Per ogni elemento si vede solo la sua cartella: il resto del server non è raggiungibile. I log dei siti sono in sola lettura.
I percorsi FTP sono quelli degli account liberi; gli account legati a un sito usano le cartelle del sito.</p></section>');
        },

        // ------------------------------------------------------- cartella ----
        'GET /files/view' => function () {
            $e = fm_el(); $dir = fm_dir(); $search = is_string($_GET['cerca'] ?? '') ? ($_GET['cerca'] ?? '') : '';
            $more = false; $err = null;
            $items = fm_list($e['id'], $dir, $search, $err, $more);
            if ($items === null) {
                flash('error', 'Cartella non disponibile.', (string)$err);
                redirect($dir === '' ? '/files' : fm_url($e['id']));
            }
            $rows = ''; $types = []; $canGet = can('files.download'); $canEdit = can('files.manage') && !$e['ro'];
            foreach ($items as $f) {
                $types[] = $f['type'];
                $enc = rawurlencode($f['name']);
                $prot = $e['kind'] === 'docker' && $dir === '' && $f['name'] === 'compose.yaml';
                $label = h(str_replace(["\n", "\r", "\t"], ['␊', '␍', '␉'], $f['name']));
                if ($f['dir']) $a = '<a class="fm-name fm-dir" href="' . h(fm_url($e['id'], fm_join($dir, $f['name']))) . '">' . $label . '</a>';
                elseif ($f['file'] && $canGet) $a = '<a class="fm-name fm-file" title="Apri" data-open="' . h($enc) . '" href="/files/edit?e=' . h(rawurlencode($e['id']) . '&p=' . rawurlencode($dir) . '&n=' . $enc) . '">' . $label . '</a>';
                else $a = '<span class="fm-name fm-file">' . $label . '</span>';
                $rows .= '<tr' . filter_row(['nome' => $f['name'], 'tipo' => $f['type'], 'dim' => $f['dir'] ? '' : (string)$f['size'],
                        'vis' => str_starts_with($f['name'], '.') ? 'nascosti' : 'visibili'])
                    . ' data-dir="' . ($f['dir'] ? '1' : '0') . '" data-s-nome="' . h($f['name']) . '" data-s-tipo="' . h($f['type']) . '" data-s-dim="' . ($f['dir'] ? -1 : $f['size'])
                    . '" data-s-data="' . $f['mtime'] . '" data-s-prop="' . h($f['user'] . ':' . $f['group']) . '" data-s-perm="' . h($f['perm']) . '">'
                    . '<td class="fm-check"><input type="checkbox" class="fm-sel" value="' . h($enc) . '" aria-label="Seleziona ' . $label . '"' . ($prot ? ' data-prot="1"' : '') . '></td>'
                    . '<td class="wrap">' . $a . ($f['link'] ? ' <small class="muted">→ ' . h($f['target']) . '</small>' : '')
                    . ($prot ? ' <small class="muted">si modifica dalla <a href="/docker/app?name=' . h($e['name']) . '">pagina dell\'app</a></small>' : '') . '</td>'
                    . '<td>' . h($f['type']) . '</td><td class="num"' . ($f['dir'] ? '' : ' title="' . number_format($f['size'], 0, ',', '.') . ' byte"') . '>' . ($f['dir'] && !$f['link'] ? '<span class="fm-calc" data-size="' . h($enc) . '">…</span>' : ($f['dir'] || $f['link'] ? '—' : h(sites_bytes($f['size'])))) . '</td>'
                    . '<td class="nowrap">' . date('d/m/Y H:i', $f['mtime']) . '</td><td><small>' . h($f['user'] . ':' . $f['group']) . '</small></td><td><code>' . h($f['perm']) . '</code></td></tr>';
            }
            $hidden = csrf_field() . '<input type="hidden" name="e" value="' . h($e['id']) . '"><input type="hidden" name="p" value="' . h(rawurlencode($dir)) . '">';
            $selForm = fn(string $action, string $id = '') => '<form method="post" action="' . $action . '" class="fm-selform"' . ($id !== '' ? ' id="' . $id . '"' : '') . '>' . $hidden . '<input type="hidden" name="sel">';
            $info = server_info();
            $up = $dir === '' ? '' : '<tr class="fm-up"><td></td><td colspan="6"><a class="fm-name fm-dir" href="'
                . h(fm_url($e['id'], str_contains($dir, '/') ? dirname($dir) : '')) . '">..</a> <small class="muted">cartella superiore</small></td></tr>';
            $bar = '<div class="fm-bar"><span class="fm-count muted">Nessun elemento selezionato</span>'
                . ($canGet ? '<button type="button" class="btn" data-need="one" data-only="file" id="fm-open">Apri</button>' : '')
                . only('/files/download', $selForm('/files/download') . '<button class="btn" data-need="1">Scarica</button></form>');
            $panels = '';
            if ($canEdit) {
                $bar .= '<button type="button" class="btn" data-need="1" data-edit data-panel="fm-move">Sposta</button>'
                    . '<button type="button" class="btn" data-need="one" data-edit data-panel="fm-rename">Rinomina</button>'
                    . '<button type="button" class="btn" data-need="one" data-only="archive" data-archives="' . h(implode(' ', FM_ARCHIVES)) . '" data-panel="fm-unpack">Decomprimi</button>'
                    . $selForm('/files/delete') . '<button class="btn warn" data-need="1" data-edit>Elimina</button></form>'
                    . '<span class="fm-sep"></span><button type="button" class="btn" data-panel="fm-mkdir">Nuova cartella</button>'
                    . '<button type="button" class="btn primary" data-panel="fm-upload">Carica</button>';
                $panels = fm_panel('fm-move', 'Sposta in un\'altra cartella', '<p class="muted">Scegli la cartella di destinazione, sempre dentro <b>' . h($e['name']) . '</b>.</p>
<div class="fm-tree" data-e="' . h($e['id']) . '" data-p="' . h(rawurlencode($dir)) . '"><p class="fm-tree-path"></p><ul></ul></div>'
                    . $selForm('/files/move') . '<input type="hidden" name="dest"><div class="buttons"><button class="btn primary">Sposta qui</button><button type="button" class="btn" data-close>Annulla</button></div></form>')
                    . fm_panel('fm-rename', 'Rinomina', $selForm('/files/rename') . '<label>Nuovo nome <input name="name" maxlength="255" required autocomplete="off" spellcheck="false"></label>
<div class="buttons"><button class="btn primary">Rinomina</button><button type="button" class="btn" data-close>Annulla</button></div></form>')
                    . fm_panel('fm-unpack', 'Decomprimi l\'archivio', $selForm('/files/unpack') . '<p>Dove decomprimere <b class="fm-unpack-name"></b>?</p>
<label class="check"><input type="radio" name="where" value="here" checked> Nella directory corrente</label>
<label class="check"><input type="radio" name="where" value="sub"> Nella directory indicata</label>
<label class="fm-unpack-sub" hidden>Sottodirectory di quella corrente (creata se non esiste) <input name="sub" maxlength="1000" autocomplete="off" spellcheck="false"></label>
<label>Se un file esiste già <select name="policy"><option value="skip">salta: tieni quello sul server</option><option value="overwrite">sovrascrivi</option></select></label>
<p class="muted">L\'archivio non viene eliminato. Può contenere fino a ' . h($info['files_max_extract_mb'] ?? '2048') . ' MB e '
                        . number_format((int)($info['files_max_extract_files'] ?? 50000), 0, ',', '.') . ' file. Tipi gestiti: ' . h(implode(', ', FM_ARCHIVES)) . '.</p>
<div class="buttons"><button class="btn primary">Decomprimi</button><button type="button" class="btn" data-close>Annulla</button></div></form>')
                    . fm_panel('fm-mkdir', 'Nuova cartella', '<form method="post" action="/files/mkdir">' . $hidden . '<label>Nome <input name="name" maxlength="255" required autocomplete="off" spellcheck="false"></label>
<div class="buttons"><button class="btn primary">Crea</button><button type="button" class="btn" data-close>Annulla</button></div></form>')
                    . fm_panel('fm-upload', 'Carica in questa cartella', '<form method="post" action="/files/upload" id="fm-upform" data-chunk="' . FM_CHUNK . '">' . $hidden . '
<label class="fm-drop">Scegli uno o più file, oppure trascinali qui <input type="file" multiple required></label>
<label class="check"><input type="checkbox" name="extract" value="1"> Estrai gli zip in questa cartella (gli zip non vengono conservati)</label>
<label>Se un file esiste già <select name="policy"><option value="skip">salta: tieni quello sul server</option><option value="overwrite">sovrascrivi</option></select></label>
<p class="muted">Al massimo ' . h($info['files_max_upload_mb'] ?? '1024') . ' MB per file; uno zip da estrarre può contenere fino a '
                        . h($info['files_max_extract_mb'] ?? '2048') . ' MB e ' . number_format((int)($info['files_max_extract_files'] ?? 50000), 0, ',', '.') . ' file.</p>
<ul class="fm-progress"></ul>
<div class="buttons"><button class="btn primary">Carica</button><button type="button" class="btn" data-close>Chiudi</button></div></form>');
            }
            $bar = $canGet || $canEdit ? $bar . '</div>' : '';
            $warn = '';
            if ($e['kind'] === 'docker' && function_exists('dk_apps') && $canEdit && (dk_apps()[$e['name']]['run'] ?? 0) > 0) {
                $warn = '<div class="flash warn"><strong>L\'app è in funzione.</strong> Eliminare, spostare o sovrascrivere file in uso (per esempio di un database) può danneggiarne i dati: '
                    . 'se serve, <a href="/docker/app?name=' . h($e['name']) . '">ferma prima l\'app</a>.</div>';
            }
            $searchBox = '';
            if ($more || $search !== '') {
                $searchBox = ($more ? '<div class="flash warn"><strong>Cartella molto grande:</strong> sono mostrati solo ' . number_format(FM_MAX_ROWS, 0, ',', '.')
                    . ' elementi. Ordinamento e filtri valgono solo per questi: usa la ricerca per trovare gli altri.</div>' : '')
                    . '<form method="get" action="/files/view" class="fm-search"><input type="hidden" name="e" value="' . h($e['id']) . '"><input type="hidden" name="p" value="' . h($dir) . '">'
                    . '<input name="cerca" value="' . h($search) . '" placeholder="cerca nel nome, in tutta la cartella"><button class="btn">Cerca</button>'
                    . ($search !== '' ? '<a class="btn" href="' . h(fm_url($e['id'], $dir)) . '">Mostra tutto</a>' : '') . '</form>';
            }
            $th = fn(string $k, string $l, string $c = '') => '<th' . ($c !== '' ? ' class="' . $c . '"' : '') . '><button type="button" class="fm-sort" data-sort="' . $k . '">' . $l . '</button></th>';
            if (!$canGet) $searchBox .= '<p class="muted">Sola lettura: vedi i nomi dei file, ma non puoi aprirli né scaricarli.</p>';
            page(fm_title($e), $warn . $searchBox . ($canGet ? fm_editor($e, $dir) : '') . '<section class="card fm' . ($bar === '' ? ' fm-ro' : '') . '" id="fm">' . $bar . $panels
                . ($items ? filter_bar('fm-table', [
                    ['key' => 'nome', 'label' => 'Nome', 'type' => 'text', 'placeholder' => 'es. .php, index'],
                    ['key' => 'tipo', 'label' => 'Tipo', 'type' => 'multi', 'options' => filter_options($types)],
                    ['key' => 'dim', 'label' => 'Dimensione (KB)', 'type' => 'range', 'unit' => 1024],
                    ['key' => 'vis', 'label' => 'File nascosti', 'type' => 'multi', 'options' => ['visibili' => 'visibili', 'nascosti' => 'nascosti (con il punto)']],
                ]) : '') . '<table id="fm-table"><tr><th class="fm-check"><input type="checkbox" id="fm-all" aria-label="Seleziona tutti"></th>'
                . $th('nome', 'Nome') . $th('tipo', 'Tipo') . $th('dim', 'Dimensione', 'num') . $th('data', 'Ultima modifica') . $th('prop', 'Proprietario') . $th('perm', 'Permessi') . '</tr>'
                . $up . $rows . ($items ? '' : '<tr><td></td><td colspan="6" class="muted">' . ($search !== '' ? 'Nessun nome corrisponde alla ricerca.' : 'La cartella è vuota.') . '</td></tr>') . '</table>'
                . '<p class="muted" id="fm-total" data-e="' . h($e['id']) . '" data-p="' . h(rawurlencode($dir)) . '" hidden></p>'
                . ($e['ro'] ? '<p class="muted">I log sono in sola lettura' . ($canGet ? ': si possono consultare e scaricare' : '') . '.</p>' : '') . '</section>', fm_crumbs($e, $dir));
        },

        'GET /files/dirs' => function () {   // sottocartelle, per la scelta della destinazione
            $e = fm_el();
            $r = fm_run('dirs', $e['id'], [fm_dir()]);
            if (!$r['ok']) fm_json(['ok' => false, 'msg' => fm_err($r)]);
            fm_json(['ok' => true, 'dirs' => array_map(fn($n) => ['n' => rawurlencode($n), 'l' => $n], array_values(array_filter(explode("\0", $r['out']), fn($n) => $n !== '')))]);
        },

        // Dimensione delle sottocartelle, chiesta da files.js a pagina già aperta: in quelle grandi richiede tempo
        'GET /files/sizes' => function () {
            $e = fm_el(); $one = get('una') === '1';
            session_write_close();   // le altre pagine non devono aspettare il calcolo
            $r = fm_run('sizes', $e['id'], [fm_dir(), $one ? 'one' : 'all']);
            if (!$r['ok']) fm_json(['ok' => false, 'msg' => fm_err($r)]);
            $sizes = []; $total = null;
            foreach (explode("\0", $r['out']) as $l) {
                if (!str_contains($l, "\t")) continue;
                [$b, $n] = explode("\t", $l, 2);
                $v = ['b' => (int)$b, 't' => sites_bytes((int)$b)];
                if ($n === '.') $total = $v; else $sizes[rawurlencode(substr($n, 2))] = $v;
            }
            fm_json(['ok' => true, 'sizes' => (object)$sizes, 'total' => $total]);
        },

        // ------------------------------------------------------- download ----
        'GET /files/get' => function () {
            $e = fm_el(); $n = $_GET['n'] ?? '';
            if (!is_string($n) || $n === '') redirect(fm_url($e['id'], fm_dir()));
            fm_download($e, fm_dir(), [$n], false);
        },
        'POST /files/download' => function () {
            $e = fm_el(); $dir = fm_dir(); $names = fm_sel();
            if (!$names) { flash('warn', 'Seleziona almeno un elemento.'); redirect(fm_url($e['id'], $dir)); }
            // Un solo file: così com'è. Se è una cartella (o un collegamento a una cartella) serve lo zip
            $zip = count($names) > 1;
            if (!$zip) {
                $c = fm_run('count', $e['id'], [$dir, $names[0]]);
                $zip = $c['ok'] && (int)(explode("\t", trim($c['out']))[1] ?? 0) > 0;
            }
            fm_download($e, $dir, $names, $zip);
        },

        // ------------------------------------------------- file di testo ----
        'GET /files/edit' => function () {   // editor in una scheda propria del browser
            $e = fm_el(); $dir = fm_dir(); $n = fm_name();
            if ($n === '') redirect(fm_url($e['id'], $dir));
            page(mb_scrub($n, 'UTF-8'), fm_editor($e, $dir, $n), fm_crumbs($e, $dir));
        },
        'GET /files/text' => function () {
            $e = fm_el(); $dir = fm_dir(); $n = fm_name();
            $t = fm_text($e, $dir, $n);
            fm_audit('apri', $e, $dir, [$n], $t['ok']);
            fm_json($t);
        },
        'POST /files/save' => function () {
            $e = fm_el(); $dir = fm_dir(); $n = fm_name(); $f = $_FILES['data'] ?? null;
            if (!is_array($f) || $f['error'] !== UPLOAD_ERR_OK) fm_json(['ok' => false, 'msg' => 'Contenuto non ricevuto: file non salvato']);
            $text = (string)file_get_contents($f['tmp_name']);
            if (!mb_check_encoding($text, 'UTF-8')) fm_json(['ok' => false, 'msg' => 'Contenuto non valido: file non salvato']);
            if (post('enc') === 'latin1') {
                $l = mb_convert_encoding($text, 'ISO-8859-1', 'UTF-8');
                if (mb_convert_encoding($l, 'UTF-8', 'ISO-8859-1') !== $text) {
                    fm_json(['ok' => false, 'msg' => 'Il file è in codifica ISO-8859-1 e il testo contiene caratteri che lì non esistono (per esempio € o emoji): toglili per salvare']);
                }
                $text = $l;
            }
            if (post('bom') === '1') $text = "\u{FEFF}" . $text;
            $r = helper(['files', 'write', $e['id']], fm_stdin([$dir, $n, post('sha'), strlen($text)]) . $text);
            $res = explode("\t", trim($r['out']));
            if ($r['ok'] && $res[0] === 'conflict') fm_json(['ok' => false, 'conflict' => true, 'msg' => 'Il file sul server è cambiato dopo che l\'hai aperto']);
            fm_audit('salva', $e, $dir, [$n], $r['ok']);
            if (!$r['ok']) fm_json(['ok' => false, 'msg' => fm_err($r)]);
            if (post('close') === '1') flash('ok', 'File «' . mb_scrub($n, 'UTF-8') . '» salvato.');
            fm_json(['ok' => true, 'sha' => $res[1] ?? '']);
        },

        // ------------------------------------------------------- modifica ----
        'POST /files/unpack' => function () {
            $e = fm_el(); $dir = fm_dir(); $n = fm_sel()[0] ?? ''; $here = post('where') !== 'sub';
            $sub = $here ? '' : rtrim((string)($_POST['sub'] ?? ''), '/');
            if ($n === '') { flash('warn', 'Seleziona un archivio.'); redirect(fm_url($e['id'], $dir)); }
            if (!$here && trim($sub) === '') { flash('error', 'Archivio non decompresso.', 'Scrivi il nome della directory.'); redirect(fm_url($e['id'], $dir)); }
            $r = fm_run('unpack', $e['id'], [$dir, $n, $sub, post('policy') === 'overwrite' ? 'overwrite' : 'skip']);
            fm_audit('decomprimi', $e, $dir, [$n . ($here ? '' : ' in ' . $sub)], $r['ok']);
            if ($r['ok']) {
                $c = explode("\t", trim($r['out'])) + ['', '0', '0', '0', ''];
                flash('ok', "Archivio «{$n}» decompresso" . ($here ? '' : " in «{$sub}»") . ": {$c[1]} file nuovi, {$c[2]} sostituiti, {$c[3]} saltati perché già presenti."
                    . ($c[4] === 'yes' ? ' Il file compose.yaml contenuto nell\'archivio è stato ignorato: si modifica dalla pagina dell\'app.' : ''));
            } else flash('error', 'Archivio non decompresso.', fm_err($r));
            redirect(fm_url($e['id'], $r['ok'] && !$here ? fm_join($dir, $sub) : $dir));
        },
        'POST /files/mkdir' => function () {
            $e = fm_el(); $dir = fm_dir(); $n = (string)($_POST['name'] ?? '');
            $r = fm_run('mkdir', $e['id'], [$dir, $n]);
            fm_audit('nuova cartella', $e, $dir, [$n], $r['ok']);
            $r['ok'] ? flash('ok', "Cartella «{$n}» creata.") : flash('error', 'Cartella non creata.', fm_err($r));
            redirect(fm_url($e['id'], $dir));
        },
        'POST /files/rename' => function () {
            $e = fm_el(); $dir = fm_dir(); $s = fm_sel(); $n = (string)($_POST['name'] ?? '');
            if (count($s) !== 1) { flash('warn', 'Seleziona un solo elemento da rinominare.'); redirect(fm_url($e['id'], $dir)); }
            $r = fm_run('rename', $e['id'], [$dir, $s[0], $n]);
            fm_audit('rinomina', $e, $dir, [$s[0] . ' in ' . $n], $r['ok']);
            $r['ok'] ? flash('ok', mb_scrub("«{$s[0]}» rinominato in «{$n}».", 'UTF-8')) : flash('error', 'Rinomina non riuscita.', fm_err($r));
            redirect(fm_url($e['id'], $dir));
        },
        'POST /files/move' => function () {
            $e = fm_el(); $dir = fm_dir(); $s = fm_sel(); $dest = trim(rawurldecode((string)($_POST['dest'] ?? '')), '/');
            if (!$s) { flash('warn', 'Seleziona almeno un elemento.'); redirect(fm_url($e['id'], $dir)); }
            $r = fm_run('mv', $e['id'], array_merge([$dir, $dest], $s));
            fm_audit('sposta', $e, $dir, array_merge(['in /' . $dest], $s), $r['ok']);
            $r['ok'] ? flash('ok', count($s) . (count($s) === 1 ? ' elemento spostato' : ' elementi spostati') . mb_scrub(" in /$dest.", 'UTF-8'))
                     : flash('error', 'Spostamento non riuscito.', fm_err($r));
            redirect(fm_url($e['id'], $dir));
        },
        'POST /files/delete' => function () {
            $e = fm_el(); $dir = fm_dir(); $s = fm_sel(); $back = fm_url($e['id'], $dir);
            if (!$s) { flash('warn', 'Seleziona almeno un elemento.'); redirect($back); }
            if (post('confirm') === '1') {
                $r = fm_run('rm', $e['id'], array_merge([$dir], $s));
                fm_audit('elimina', $e, $dir, $s, $r['ok']);
                $r['ok'] ? flash('ok', count($s) === 1 ? '1 elemento eliminato.' : count($s) . ' elementi eliminati.') : flash('error', 'Eliminazione non completata.', fm_err($r));
                redirect($back);
            }
            // Prima richiesta: riepilogo di ciò che verrà eliminato
            $c = fm_run('count', $e['id'], array_merge([$dir], $s));
            if (!$c['ok']) { flash('error', 'Eliminazione non possibile.', fm_err($c)); redirect($back); }
            [$nf, $nd, $by] = array_map('intval', explode("\t", trim($c['out'])) + [1 => 0, 2 => 0]);
            $list = '';
            foreach (array_slice($s, 0, 100) as $n) $list .= '<li><code>' . h($n) . '</code></li>';
            if (count($s) > 100) $list .= '<li>e altri ' . (count($s) - 100) . '</li>';
            page('Conferma eliminazione', '<section class="card narrow"><p>Stai per eliminare <b>' . number_format($nf, 0, ',', '.') . ' file</b>'
                . ($nd ? ' e <b>' . number_format($nd, 0, ',', '.') . ($nd === 1 ? ' cartella' : ' cartelle') . '</b>' : '') . ', in tutto <b>' . h(sites_bytes($by)) . '</b>, da <code>' . h(rtrim($e['name'] . '/' . $dir, '/')) . '</code>:</p>
<ul class="files">' . $list . '</ul><p><b>L\'eliminazione è definitiva</b>: non c\'è un cestino.</p>
<form method="post" action="/files/delete" data-busy>' . csrf_field() . '<input type="hidden" name="confirm" value="1"><input type="hidden" name="e" value="' . h($e['id']) . '"><input type="hidden" name="p" value="' . h(rawurlencode($dir)) . '">
<input type="hidden" name="sel" value="' . h(json_encode(array_map('rawurlencode', $s))) . '">
<div class="buttons"><button class="btn danger">Elimina definitivamente</button><a class="btn" href="' . h($back) . '">Annulla</a></div></form></section>', fm_crumbs($e, $dir));
        },

        // ---------------------------------------------------- caricamento ----
        // Richieste di files.js: start, chunk (ripetuto), finish o abort; done alla fine di tutto
        'POST /files/upload' => function () {
            $e = fm_el(); $dir = fm_dir(); $op = post('op'); $id = post('id');
            $name = rawurldecode((string)($_POST['name'] ?? '')); $size = post('size');
            $policy = post('policy') === 'overwrite' ? 'overwrite' : 'skip';
            $zip = post('extract') === '1';
            if ($op === 'done') {
                $c = $_SESSION['fm_up'] ?? ['new' => 0, 'skip' => 0, 'note' => false]; unset($_SESSION['fm_up']);
                flash('ok', 'Caricamento completato: ' . ($c['new'] === 1 ? '1 file salvato' : $c['new'] . ' file salvati')
                    . ($c['skip'] ? ', ' . $c['skip'] . ($c['skip'] === 1 ? ' saltato perché già presente' : ' saltati perché già presenti') : '') . '.'
                    . ($c['note'] ? ' Il file compose.yaml contenuto nello zip è stato ignorato: si modifica dalla pagina dell\'app.' : ''));
                fm_json(['ok' => true]);
            }
            if (!preg_match('/^[0-9a-f]{32}$/', $id)) fm_json(['ok' => false, 'msg' => 'Richiesta non valida']);
            if ($op === 'chunk') {
                $f = $_FILES['data'] ?? null;
                if (!is_array($f) || $f['error'] !== UPLOAD_ERR_OK) fm_json(['ok' => false, 'msg' => 'Blocco non ricevuto (spazio temporaneo esaurito?)']);
                $r = helper_file(['files', 'upload-chunk', $e['id']], fm_stdin([$dir, $id, post('pos')]), $f['tmp_name']);
            } elseif ($op === 'start') {
                $r = fm_run('upload-start', $e['id'], [$dir, $id, $name, $size, $policy, $zip ? 'zip' : 'file']);
            } elseif ($op === 'finish') {
                $r = $zip ? fm_run('extract', $e['id'], [$dir, $id, $size, $policy]) : fm_run('upload-finish', $e['id'], [$dir, $id, $name, $size, $policy]);
                fm_audit($zip ? 'carica ed estrai' : 'carica', $e, $dir, [$name], $r['ok']);
            } elseif ($op === 'abort') {
                $r = fm_run('upload-abort', $e['id'], [$dir, $id]);
            } else {
                fm_json(['ok' => false, 'msg' => 'Richiesta non valida']);
            }
            if (!$r['ok']) fm_json(['ok' => false, 'msg' => fm_err($r)]);
            $res = explode("\t", trim($r['out']));
            $c = $_SESSION['fm_up'] ?? ['new' => 0, 'skip' => 0, 'note' => false];
            $msg = '';
            if ($res[0] === 'skip') { $c['skip']++; $msg = 'saltato: esiste già'; }
            elseif ($op === 'finish' && $zip) {
                $c['new'] += (int)$res[1] + (int)$res[2]; $c['skip'] += (int)$res[3]; $c['note'] = $c['note'] || ($res[4] ?? '') === 'yes';
                $msg = 'estratto: ' . $res[1] . ' nuovi, ' . $res[2] . ' sostituiti, ' . $res[3] . ' saltati';
            } elseif ($op === 'finish') { $c['new']++; $msg = 'salvato'; }
            $_SESSION['fm_up'] = $c;
            fm_json(['ok' => true, 'state' => $res[0], 'msg' => $msg]);
        },
    ],
];
