<?php
declare(strict_types=1);
require __DIR__ . '/../app/core.php';
require __DIR__ . '/../app/layout.php';

header('X-Frame-Options: DENY');
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: same-origin');
header("Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self'");

start_session();
$GLOBALS['modules'] = load_modules();

// Tutte le pagine richiedono il login, tranne la pagina di login stessa
$path = rtrim(parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/', '/') ?: '/';
if (!current_user() && $path !== '/login') {
    redirect('/login');
}
dispatch($GLOBALS['modules']);
