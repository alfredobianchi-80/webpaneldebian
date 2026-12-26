<?php
/** Modulo: Backups (gestione dei backup di siti, database, posta e configurazione), da implementare */
declare(strict_types=1);

return [
    'id' => 'backups', 'title' => 'Backups', 'path' => '/backups', 'order' => 82,
    'access' => ['GET /backups' => 'backups.view'],
    'routes' => [
        'GET /backups' => function () {
            page('Backups', '<section class="card"><p>Funzionalità non ancora implementata</p></section>');
        },
    ],
];
