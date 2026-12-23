<?php
declare(strict_types=1);
require __DIR__ . '/../app/core.php';
require __DIR__ . '/../app/layout.php';

header('X-Frame-Options: DENY');
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: same-origin');
// script-src con nonce (niente 'unsafe-inline'): vale solo lo <script> del pannello
// che porta il nonce di questa richiesta; un eventuale script iniettato non parte.
header("Content-Security-Policy: default-src 'self'; script-src 'self' 'nonce-" . csp_nonce() . "'; style-src 'self'");

start_session();
$GLOBALS['modules'] = load_modules();

// Tutte le pagine richiedono il login, tranne la pagina di login stessa e, dopo la
// password, quelle del secondo passaggio (codice o associazione dell'app)
$path = rtrim(parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/', '/') ?: '/';
const PENDING_PATHS = ['/login/code', '/login/setup', '/login/later', '/login/cancel', '/mfa/qr'];
if (!current_user() && $path !== '/login' && !(in_array($path, PENDING_PATHS, true) && pending_user())) {
    redirect('/login');
}
dispatch($GLOBALS['modules']);
