<?php
/**
 * Template delle app Docker: file compose da cui partire per una nuova app.
 *
 * Ogni template ha un identificativo e una o più versioni (0, 1, 2...), nella tabella
 * docker_templates del pannello. Una nuova versione rende superate le precedenti;
 * eliminandone una, la più alta rimasta torna in uso. Un template non è collegato
 * alle app create: il file viene copiato nel modulo e controllato alla creazione.
 */
declare(strict_types=1);

const TPL_CODE = '[a-z0-9][a-z0-9_.\-]{0,39}';
// I file possono contenere password: solo per chi gestisce Docker, come il file compose delle app
const TPL_ACCESS = [
    'GET /docker/templates' => 'docker.manage', 'GET /docker/templates/edit' => 'docker.manage', 'GET /docker/templates/compose' => 'docker.manage',
    'POST /docker/templates/save' => 'docker.manage', 'POST /docker/templates/delete' => 'docker.manage',
];

/** Schede della pagina Docker: solo quelle permesse, nessuna barra se ne resta una */
function dk_tabs(string $cur): string {
    $h = []; foreach (['/docker' => 'Docker', '/docker/templates' => 'Template'] as $u => $l) {
        if (can_route('GET ' . $u)) $h[] = '<a href="' . $u . '"' . ($u === $cur ? ' class="active" aria-current="page"' : '') . '>' . $l . '</a>';
    }
    return count($h) > 1 ? '<nav class="tabs page-tabs">' . implode('', $h) . '</nav>' : '';
}
function tpl_get(int $id): ?array { return db_row('SELECT * FROM docker_templates WHERE id=?', [$id]); }
function tpl_name(array $t): string { return $t['code'] . ' versione ' . $t['version']; }
/** Template dalla richiesta; se non esiste torna all'elenco */
function tpl_param(): array {
    $t = tpl_get((int)($_POST['id'] ?? $_GET['id'] ?? 0));
    if (!$t) { flash('error', 'Template non trovato.'); redirect('/docker/templates'); }
    return $t;
}
function tpl_categories(): array {
    return db()->query("SELECT DISTINCT category FROM docker_templates WHERE category<>'' ORDER BY category COLLATE NOCASE")->fetchAll(PDO::FETCH_COLUMN);
}

/** Scelta del template nel modulo «Nuova app»: solo le versioni in uso, divise per categoria */
function tpl_select(): string {
    $groups = [];
    foreach (db()->query('SELECT id, code, version, description, category FROM docker_templates WHERE obsolete=0 ORDER BY category COLLATE NOCASE, code, version DESC')->fetchAll() as $t) {
        $groups[$t['category']][] = $t;
    }
    $opts = '';
    foreach ($groups as $cat => $list) {
        $opts .= '<optgroup label="' . h($cat === '' ? 'senza categoria' : (string)$cat) . '">';
        foreach ($list as $t) $opts .= '<option value="' . (int)$t['id'] . '">' . h($t['code'] . ' v' . $t['version'] . ($t['description'] !== '' ? ' - ' . mb_strimwidth($t['description'], 0, 60, '…') : '')) . '</option>';
        $opts .= '</optgroup>';
    }
    return '<label>Template (facoltativo) <select id="dk-tpl"><option value="" data-default>nessuno: scrivo il file a mano</option>' . $opts . '</select></label>
<p class="muted">' . ($opts === '' ? 'Non ci sono ancora template. ' : 'Il template riempie il file compose, che puoi poi modificare. ') . '<a href="/docker/templates">Gestisci i template</a></p>';
}

function tpl_draft(array $d): never {
    $_SESSION['tpl_draft'] = $d;
    redirect('/docker/templates/edit?do=' . urlencode($d['do']) . ($d['id'] ? '&id=' . $d['id'] : ''));
}

function tpl_routes(): array { return [
    'GET /docker/templates' => function () {
        $rows = ''; $cats = [];
        foreach (db()->query('SELECT * FROM docker_templates ORDER BY code, version DESC')->fetchAll() as $t) {
            $old = (int)$t['obsolete'] === 1;
            $cats[] = $t['category'];
            $rows .= '<tr' . filter_row(['codice' => $t['code'], 'descrizione' => $t['description'], 'categoria' => $t['category'], 'superato' => $old ? 'si' : 'no']) . '>'
                . '<td class="fm-check"><input type="radio" name="tpl" class="tp-sel" value="' . (int)$t['id'] . '" data-name="' . h(tpl_name($t)) . '" aria-label="Seleziona ' . h(tpl_name($t)) . '"></td>'
                . '<td><b>' . h($t['code']) . '</b></td><td class="num">' . (int)$t['version'] . '</td><td>' . h($t['description']) . '</td><td>' . h($t['category']) . '</td>'
                . '<td>' . ($old ? '<span class="badge off">sì</span>' : '<span class="badge ok">no</span>') . '</td>'
                . '<td class="nowrap"><small>' . h($t['updated']) . ' UTC' . ($t['updated_by'] !== '' ? '<br>' . h($t['updated_by']) : '') . '</small></td></tr>';
        }
        $go = fn(string $do, string $label) => '<form method="get" action="/docker/templates/edit"><input type="hidden" name="do" value="' . $do . '"><input type="hidden" name="id"><button class="btn" data-tpl disabled>' . $label . '</button></form>';
        page('Docker', dk_tabs('/docker/templates') . '<section class="card" id="tp"><div class="fm-bar"><span class="fm-count muted">Nessun template selezionato</span>'
            . $go('edit', 'Modifica') . $go('version', 'Nuova versione') . $go('clone', 'Clona')
            . '<form method="post" action="/docker/templates/delete" id="tp-del" data-confirm="Eliminare il template?">' . csrf_field() . '<input type="hidden" name="id"><button class="btn warn" data-tpl disabled>Elimina</button></form>'
            . '<span class="fm-sep"></span><a class="btn primary" href="/docker/templates/edit?do=new">Nuovo</a></div>'
            . ($rows === '' ? '<p class="muted">Nessun template. Con «Nuovo» ne crei uno, da scegliere poi quando aggiungi un\'app.</p>' : filter_bar('tp-table', [
                ['key' => 'codice', 'label' => 'Identificativo', 'type' => 'text', 'placeholder' => 'es. gitea'],
                ['key' => 'descrizione', 'label' => 'Descrizione', 'type' => 'text'],
                ['key' => 'categoria', 'label' => 'Categoria', 'type' => 'multi', 'options' => filter_options($cats)],
                ['key' => 'superato', 'label' => 'Superato', 'type' => 'multi', 'options' => ['no' => 'no', 'si' => 'sì']],
            ]) . '<table id="tp-table"><tr><th class="fm-check"></th><th>Identificativo</th><th class="num">Versione</th><th>Descrizione</th><th>Categoria</th><th>Superato</th><th>Ultima modifica</th></tr>' . $rows . '</table>
<p class="muted">Per una nuova app si possono scegliere solo le versioni non superate. Modificare o eliminare un template non cambia le app già create.</p>')
            . '</section>' . asset_script('templates.js'));
    },

    'GET /docker/templates/edit' => function () {
        $do = in_array(get('do'), ['new', 'edit', 'version', 'clone'], true) ? get('do') : 'new';
        $t = $do === 'new' ? null : tpl_param();
        $d = $t ?? ['id' => 0, 'code' => '', 'version' => 0, 'description' => '', 'category' => '', 'compose' => '', 'obsolete' => 0];
        if ($do === 'clone') $d['code'] = '';
        $draft = $_SESSION['tpl_draft'] ?? null; unset($_SESSION['tpl_draft']);
        if ($draft && $draft['do'] === $do && $draft['id'] === (int)$d['id']) $d = array_intersect_key($draft, $d) + $d;
        $next = $do === 'version' ? (int)db_value('SELECT MAX(version) FROM docker_templates WHERE code=?', [$t['code']]) + 1 : ($do === 'edit' ? (int)$t['version'] : 0);
        $title = match ($do) { 'edit' => 'Modifica ' . tpl_name($t), 'version' => 'Nuova versione di ' . $t['code'], 'clone' => 'Clona ' . tpl_name($t), default => 'Nuovo template' };
        $dl = '';
        foreach (tpl_categories() as $c) $dl .= '<option value="' . h($c) . '">';
        $fixed = in_array($do, ['edit', 'version'], true);
        page($title, '<section class="card"><form method="post" action="/docker/templates/save" data-busy>' . csrf_field()
            . '<input type="hidden" name="do" value="' . $do . '"><input type="hidden" name="id" value="' . (int)$d['id'] . '">
<div class="row"><label>Identificativo ' . ($fixed ? '<input value="' . h($d['code']) . '" disabled>' : '<input name="code" value="' . h($d['code']) . '" pattern="' . TPL_CODE . '" maxlength="40" required autofocus placeholder="es. gitea" title="lettere minuscole, numeri, . _ -">') . '</label>
<label>Versione <input value="' . $next . '" disabled></label></div>
<label>Descrizione <input name="description" maxlength="200" value="' . h($d['description']) . '" placeholder="es. Server git con database SQLite"></label>
<label>Categoria <input name="category" list="tp-cats" maxlength="60" pattern="[^,\|]*" title="senza virgole né |" autocomplete="off" value="' . h($d['category']) . '" placeholder="scegli una categoria esistente o scrivine una nuova"></label><datalist id="tp-cats">' . $dl . '</datalist>
<label>File compose <textarea name="compose" rows="20" spellcheck="false" required placeholder="' . h(DOCKER_EXAMPLE) . '">' . h($d['compose']) . '</textarea></label>'
            . ($do === 'edit' ? '<label class="check"><input type="checkbox" name="obsolete" value="1"' . ((int)$d['obsolete'] === 1 ? ' checked' : '') . '> Superato (non proposto per le nuove app)</label>' : '')
            . ($do === 'version' ? '<p class="muted">Salvando, le versioni precedenti di ' . h($t['code']) . ' diventano superate.</p>' : '')
            . '<p class="muted">Il contenuto viene controllato quando si crea l\'app, non qui.</p>
<div class="buttons"><button class="btn primary">Salva</button><a class="btn" href="/docker/templates">Annulla</a></div></form></section>',
            ['Docker' => '/docker', 'Template' => '/docker/templates', $title => '']);
    },

    'POST /docker/templates/save' => function () {
        $do = post('do'); $id = (int)post('id');
        if (!in_array($do, ['new', 'edit', 'version', 'clone'], true)) redirect('/docker/templates');
        $t = in_array($do, ['edit', 'version'], true) ? tpl_param() : null;
        $line = fn(string $k, int $max) => mb_substr(trim(preg_replace('/\s+/u', ' ', post($k)) ?? ''), 0, $max);
        $v = ['code' => $t['code'] ?? strtolower(post('code')), 'description' => $line('description', 200), 'category' => $line('category', 60),
            'compose' => dk_compose(), 'obsolete' => post('obsolete') === '1' ? 1 : 0];
        // Stessa categoria scritta con maiuscole diverse: vale quella già presente
        foreach (tpl_categories() as $c) if (mb_strtolower($c) === mb_strtolower($v['category'])) $v['category'] = $c;
        $err = match (true) {
            !preg_match('/^' . TPL_CODE . '$/D', $v['code']) => 'Identificativo non valido: lettere minuscole, numeri, . _ - (al massimo 40).',
            (bool)preg_match('/[,|]/', $v['category']) => 'La categoria non può contenere virgole né |.',
            trim($v['compose']) === '' => 'Il file compose è vuoto.',
            strlen($v['compose']) > 262144 => 'File compose troppo grande.',
            !mb_check_encoding($v['compose'], 'UTF-8') => 'Il file compose contiene caratteri non validi.',
            default => '',
        };
        $by = (string)current_user(); $ver = 0;
        if ($err === '') {
            db()->exec('BEGIN IMMEDIATE');
            try {
                if ($do === 'edit') {
                    $ver = (int)$t['version'];
                    db()->prepare('UPDATE docker_templates SET description=?, category=?, compose=?, obsolete=?, updated=CURRENT_TIMESTAMP, updated_by=? WHERE id=?')
                        ->execute([$v['description'], $v['category'], $v['compose'], $v['obsolete'], $by, $t['id']]);
                } else {
                    $max = db_value('SELECT MAX(version) FROM docker_templates WHERE code=?', [$v['code']]);
                    if ($do !== 'version' && $max !== null) $err = 'Esiste già un template ' . $v['code'] . ': scegli un altro identificativo oppure usa «Nuova versione».';
                    else {
                        $ver = $do === 'version' ? (int)$max + 1 : 0;
                        db()->prepare('UPDATE docker_templates SET obsolete=1 WHERE code=?')->execute([$v['code']]);
                        db()->prepare('INSERT INTO docker_templates (code, version, description, category, compose, updated_by) VALUES (?,?,?,?,?,?)')
                            ->execute([$v['code'], $ver, $v['description'], $v['category'], $v['compose'], $by]);
                    }
                }
                db()->exec('COMMIT');
            } catch (Throwable $e) {
                db()->exec('ROLLBACK');
                throw $e;
            }
        }
        if ($err !== '') { flash('error', $err); tpl_draft(['do' => $do, 'id' => $id] + $v); }
        audit('template docker ' . ['new' => 'nuovo', 'edit' => 'modifica', 'version' => 'nuova versione', 'clone' => 'clona'][$do], $v['code'] . ' versione ' . $ver, true);
        flash('ok', 'Template ' . $v['code'] . ' versione ' . $ver . ' salvato.');
        redirect('/docker/templates');
    },

    'POST /docker/templates/delete' => function () {
        $t = tpl_param();
        db()->exec('BEGIN IMMEDIATE');
        try {
            db()->prepare('DELETE FROM docker_templates WHERE id=?')->execute([$t['id']]);
            // L'ultima versione rimasta torna in uso
            db()->prepare('UPDATE docker_templates SET obsolete=0 WHERE code=? AND version=(SELECT MAX(version) FROM docker_templates WHERE code=?)')->execute([$t['code'], $t['code']]);
            db()->exec('COMMIT');
        } catch (Throwable $e) {
            db()->exec('ROLLBACK');
            throw $e;
        }
        audit('template docker elimina', tpl_name($t), true);
        $left = db_value('SELECT MAX(version) FROM docker_templates WHERE code=?', [$t['code']]);
        flash('ok', 'Template ' . tpl_name($t) . ' eliminato.' . ($left !== null ? ' È in uso la versione ' . $left . '.' : ''));
        redirect('/docker/templates');
    },

    'GET /docker/templates/compose' => function () {   // per templates.js
        $t = tpl_get((int)get('id'));
        header('Content-Type: application/json; charset=utf-8');
        header('Cache-Control: no-store');
        echo json_encode($t ? ['ok' => true, 'compose' => $t['compose']] : ['ok' => false], JSON_UNESCAPED_UNICODE);
        exit;
    },
]; }
