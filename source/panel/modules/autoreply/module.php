<?php
/**
 * Modulo: risponditori automatici, per chi ha l'autorizzazione mail.autoreply ma non vede la posta.
 * Le azioni e i riquadri sono quelli del modulo Posta (mail_autoreply_html).
 */
declare(strict_types=1);

return [
    'id' => 'autoreply', 'title' => 'Risponditori', 'path' => '/autoreply', 'order' => 31,
    'enabled' => fn() => (server_info()['mail'] ?? 'no') === 'yes',
    'menu' => fn() => !can('mail.view'),      // chi vede la posta li trova nella pagina della casella
    'access' => ['GET /autoreply' => 'mail.autoreply', 'GET /autoreply/user' => 'mail.autoreply'],
    'routes' => [
        'GET /autoreply' => function () {
            $rows = ''; $domains = [];
            foreach (helper_rows(['mail-domain-list']) as [$d]) {
                foreach (helper_rows(['mail-user-list', $d]) as $u) {
                    $domains[] = $d;
                    $rows .= '<tr' . filter_row(['indirizzo' => $u[0], 'dominio' => $d]) . '><td><a href="' . h(mail_user_url($u[0])) . '"><b>' . h($u[0]) . '</b></a></td>'
                        . '<td>' . h($d) . '</td><td>' . badge($u[2] === '1') . '</td></tr>';
                }
            }
            $bar = $rows === '' ? '' : filter_bar('ar-users', [
                ['key' => 'indirizzo', 'label' => 'Indirizzo', 'type' => 'text'],
                ['key' => 'dominio', 'label' => 'Dominio', 'type' => 'multi', 'options' => filter_options($domains)],
            ]);
            if ($rows === '') $rows = '<tr><td colspan="3" class="muted">Nessuna casella.</td></tr>';
            page('Risponditori', '<section class="card"><h2>Caselle</h2>' . $bar . '
<table id="ar-users"><tr><th>Indirizzo</th><th>Dominio</th><th>Casella</th></tr>' . $rows . '</table>
<p class="muted">Apri una casella per vedere e programmare le risposte automatiche.</p></section>');
        },
        'GET /autoreply/user' => function () {
            $e = mail_user_param();
            if (!mail_user_row($e)) { flash('error', "La casella $e non esiste."); redirect('/autoreply'); }
            page($e, mail_autoreply_html($e), ['Risponditori' => '/autoreply', $e => '']);
        },
    ],
];
