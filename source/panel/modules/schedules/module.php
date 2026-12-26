<?php
/** Modulo: Schedulazione (gestione delle operazioni pianificate), da implementare */
declare(strict_types=1);

return [
    'id' => 'schedules', 'title' => 'Schedulazione', 'path' => '/schedules', 'order' => 83,
    'access' => ['GET /schedules' => 'schedules.view'],
    'routes' => [
        'GET /schedules' => function () {
            page('Schedulazione', '<section class="card"><p>Funzionalità non ancora implementata</p></section>');
        },
    ],
];
