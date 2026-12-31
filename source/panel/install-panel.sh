#!/usr/bin/env bash
# =============================================================================
# panel/install-panel.sh - Installa il pannello web di gestione (Server Panel)
# =============================================================================
# Richiamato da 02-web-stack.sh; si può anche lanciare da solo:
#   sudo bash panel/install-panel.sh
# Il pannello risponde su https://PANEL_IP:PANEL_PORT, solo dagli IP ammessi.
# =============================================================================

PANEL_SRC="$(dirname "$(readlink -f "$0")")"
BASE="$(dirname "$PANEL_SRC")"
# shellcheck source=../lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=../lib/web.sh
source "$BASE/lib/web.sh"
# shellcheck source=../lib/proxy.sh
source "$BASE/lib/proxy.sh"

require_root
require_debian
load_config

PANEL_IP="${PANEL_IP:-}"
PANEL_PORT="${PANEL_PORT:-8085}"
PANEL_ALLOWED_IPS="${PANEL_ALLOWED_IPS:-${ADMIN_ALLOWED_IPS:-}}"
# Default sicuro: solo loopback. Prima erano aperte tutte le reti private, ma su un
# VPS la rete privata del provider può essere condivisa con altri clienti. Senza un
# IP indicato il pannello si raggiunge via tunnel SSH (ssh -L $PANEL_PORT:$PANEL_IP:$PANEL_PORT):
# la richiesta arriva allora dall'indirizzo del server stesso, che va quindi ammesso;
# per l'accesso diretto imposta PANEL_ALLOWED_IPS (o ADMIN_ALLOWED_IPS) in server.conf.
if [[ -z "$PANEL_ALLOWED_IPS" ]]; then
  PANEL_ALLOWED_IPS="127.0.0.1 ::1${PANEL_IP:+ $PANEL_IP}"
  warn "PANEL_ALLOWED_IPS non impostato: il pannello sarà raggiungibile solo dal server stesso (tunnel SSH). Imposta il tuo IP in server.conf per l'accesso diretto."
fi
PANEL_ADMIN_USER="${PANEL_ADMIN_USER:-admin}"
PANEL_MFA="${PANEL_MFA:-yes}"
PHP_VER="${PHP_DEFAULT_VERSION:-$(debian_native_php)}"
SETUP_DIR=/opt/server-setup
PANEL_DIR=/opt/server-panel
DATA_DIR=/var/lib/server-panel
HELPER=/usr/local/sbin/server-panel-helper
MFA_KEY=/etc/server-setup/panel-mfa.key
cli() { runuser -u panel -- php "$PANEL_DIR/bin/panel-user.php" "$@"; }

# -----------------------------------------------------------------------------
step "Pannello 1/6 Controlli"
# -----------------------------------------------------------------------------
[[ -n "$PANEL_IP" ]] || die "PANEL_IP non impostato in config/server.conf"
[[ "$PANEL_PORT" =~ ^[0-9]+$ ]] || die "PANEL_PORT non valida: $PANEL_PORT"
if ! ip_is_local "$PANEL_IP"; then
  die "L'indirizzo $PANEL_IP non è configurato su nessuna interfaccia di rete.
       Aggiungilo alla configurazione di rete del server, poi rilancia."
fi
[[ -d "/etc/php/$PHP_VER/fpm" ]] || die "PHP $PHP_VER non installato: esegui prima 02-web-stack.sh"
ok "IP $PANEL_IP presente, porta $PANEL_PORT"

# I codici delle app di autenticazione dipendono dall'ora: con più di un minuto di
# errore vengono rifiutati tutti
clock_check() {
  local s
  for s in systemd-timesyncd chrony chronyd ntp ntpsec openntpd; do
    if systemctl is-active --quiet "$s"; then ok "Orologio sincronizzato da $s"; return; fi
  done
  if systemd-detect-virt --container --quiet; then
    warn "Il server è un container: l'ora dipende dalla macchina che lo ospita, controlla che sia sincronizzata"; return
  fi
  for s in chrony ntpsec openntpd; do
    if is_installed "$s"; then warn "$s è installato ma fermo: avvialo, altrimenti i codici MFA possono essere rifiutati"; return; fi
  done
  if apt_install systemd-timesyncd && systemctl enable --now systemd-timesyncd >/dev/null 2>&1; then
    ok "Sincronizzazione dell'orologio attivata (systemd-timesyncd)"
  else
    warn "Sincronizzazione dell'orologio non attivata: se l'ora è sbagliata i codici MFA vengono rifiutati"
  fi
}
if is_yes "$PANEL_MFA"; then clock_check; fi

# -----------------------------------------------------------------------------
step "Pannello 2/6 Script e comando privilegiato"
# -----------------------------------------------------------------------------
# bubblewrap e acl servono al file manager (file-admin.sh); bzip2, xz-utils e zstd ai suoi archivi
# lftp e sqlite3 servono ai backup (backup-admin.sh), sqlite3 e curl alla schedulazione (schedule-admin.sh); qrencode crea il codice QR per le app di autenticazione
apt_install sudo openssl zip unzip bubblewrap acl qrencode gzip bzip2 xz-utils zstd lftp sqlite3 curl "php$PHP_VER-sqlite3"
# Un backup in corso usa gli script che stanno per essere sostituiti
if [[ -f "$SETUP_DIR/backup-admin.sh" ]] && bash "$SETUP_DIR/backup-admin.sh" busy; then
  die "È in corso un backup: rilancia install-panel.sh quando è finito (pagina Backups del pannello)"
fi
# Copia stabile degli script usata dal pannello (anche se la cartella originale viene spostata)
if [[ "$BASE" != "$SETUP_DIR" ]]; then
  install -d -m 700 "$SETUP_DIR"
  cp -a "$BASE"/. "$SETUP_DIR"/
  # Cartella da cui aggiornare il pannello (Sistema > Aggiorna pannello)
  install -d -m 755 /etc/server-setup
  echo "$BASE" >/etc/server-setup/panel-source
fi
chown -R root:root "$SETUP_DIR"; chmod -R go-rwx "$SETUP_DIR"

install -m 755 -o root -g root "$PANEL_SRC/server-panel-helper" "$HELPER"
id panel &>/dev/null || useradd --system --home-dir "$DATA_DIR" --no-create-home --shell /usr/sbin/nologin panel
cat >/etc/sudoers.d/server-panel <<CONF
# Generato da install-panel.sh: il pannello può eseguire come root solo l'helper
Defaults:panel !requiretty
panel ALL=(root) NOPASSWD: $HELPER
CONF
chmod 440 /etc/sudoers.d/server-panel
visudo -cf /etc/sudoers.d/server-panel >/dev/null || { rm -f /etc/sudoers.d/server-panel; die "Regola sudo non valida"; }
ok "Helper $HELPER autorizzato per l'utente panel"
if command -v mariadb >/dev/null; then
  bash "$SETUP_DIR/db-admin.sh" grants-fix || warn "Accessi ai database non controllati: rilancia db-admin.sh grants-fix"
fi

# -----------------------------------------------------------------------------
step "Pannello 3/6 File dell'applicazione"
# -----------------------------------------------------------------------------
install -d -m 750 -o root -g panel "$PANEL_DIR"
rm -rf "${PANEL_DIR:?}"/{app,public,modules,bin}
cp -a "$PANEL_SRC"/{app,public,modules,bin} "$PANEL_DIR"/
install -m 640 "$PANEL_SRC/VERSION" "$PANEL_DIR/VERSION"
chown -R root:panel "$PANEL_DIR"
find "$PANEL_DIR" -type d -exec chmod 750 {} +
find "$PANEL_DIR" -type f -exec chmod 640 {} +
# Apache (www-data) deve solo attraversare la cartella e leggere public/
chmod 751 "$PANEL_DIR"
find "$PANEL_DIR/public" -type d -exec chmod 755 {} +
find "$PANEL_DIR/public" -type f -exec chmod 644 {} +
install -d -m 700 -o panel -g panel "$DATA_DIR" "$DATA_DIR/sessions"

install -d -m 755 /etc/server-setup
# Chiave con cui sono cifrate le chiavi delle app di autenticazione: creata una sola
# volta. Se cambia o si perde, tutti gli utenti devono riassociare l'app.
if [[ ! -s "$MFA_KEY" ]]; then
  if [[ -f "$DATA_DIR/panel.sqlite" && "$(cli mfa-status || true)" == *"app associata"* ]]; then
    warn "Chiave $MFA_KEY mancante: ne creo una nuova. Gli utenti con un'app vanno azzerati: panel-admin.sh mfa-reset <utente>"
  fi
  (umask 077; openssl rand -base64 32 >"$MFA_KEY")
fi
chown root:panel "$MFA_KEY"; chmod 640 "$MFA_KEY"
cat >/etc/server-setup/panel.php <<CONF
<?php
// Generato da install-panel.sh - $(date '+%F %T')
return [
    'data_dir'        => '$DATA_DIR',
    'helper'          => '$HELPER',
    'web_root'        => '${WEB_ROOT:-/home/web}',
    'sites_meta_dir'  => '$SITES_META_DIR',
    'mail_hostname'   => '${MAIL_HOSTNAME:-}',
    'docker_apps_dir' => '${DOCKER_APPS_DIR:-/opt/docker-apps}',
    'session_timeout' => 1800,
    'allowed_ips'     => '$PANEL_ALLOWED_IPS',
    'mfa'             => $(is_yes "$PANEL_MFA" && echo true || echo false),
    'mfa_key_file'    => '$MFA_KEY',
];
CONF
chown root:panel /etc/server-setup/panel.php; chmod 640 /etc/server-setup/panel.php
install -d -m 755 "$SITES_META_DIR"
ok "Pannello $(cat "$PANEL_SRC/VERSION") installato in $PANEL_DIR"

# -----------------------------------------------------------------------------
step "Pannello 4/6 PHP-FPM e certificato"
# -----------------------------------------------------------------------------
# Il pannello ha un proprio processo PHP-FPM (servizio server-panel), separato da
# quello dei siti: il servizio php-fpm di Debian ha /etc in sola lettura
# (ProtectSystem=full) e il pannello deve poter modificare la configurazione.
for v in $(php_installed_versions); do
  if [[ -f "/etc/php/$v/fpm/pool.d/server-panel.conf" ]]; then
    rm -f "/etc/php/$v/fpm/pool.d/server-panel.conf"; systemctl reload "php$v-fpm"
  fi
done
install -d -m 755 /etc/server-panel
cat >/etc/server-panel/php-fpm.conf <<CONF
; Generato da install-panel.sh
[global]
pid = /run/server-panel/php-fpm.pid
error_log = $DATA_DIR/php-fpm.log
daemonize = no

[server-panel]
user  = panel
group = panel
listen = /run/server-panel/fpm.sock
listen.owner = www-data
listen.group = www-data
listen.mode  = 0660
pm = ondemand
; Ogni download o caricamento del file manager occupa un processo
pm.max_children = 10
pm.process_idle_timeout = 60s
chdir = /
; open_basedir: il pannello legge solo le proprie cartelle. Se un sito riuscisse
; a dirottare una richiesta su questo processo (utente panel, che può usare sudo
; sull'helper), non potrebbe comunque far eseguire il proprio PHP: lo script
; sarebbe fuori da open_basedir e verrebbe rifiutato. L'esecuzione dell'helper
; (proc_open/sudo) non è limitata da open_basedir, quindi il pannello funziona.
php_admin_value[open_basedir] = $PANEL_DIR/:$DATA_DIR/:/etc/server-setup/:/etc/php/:/usr/share/php/:/proc/:/tmp/
php_admin_value[session.save_path] = $DATA_DIR/sessions
php_admin_value[session.gc_maxlifetime] = 3600
php_admin_value[error_log] = $DATA_DIR/php_error.log
php_admin_flag[log_errors] = on
php_admin_flag[display_errors] = off
; Caricamenti: zip degli aggiornamenti (Sistema, al massimo 64 MB) e file manager,
; che invia i file a blocchi da 16 MB: i suoi limiti sono FILES_MAX_* in server.conf
php_admin_flag[file_uploads] = on
php_admin_value[upload_max_filesize] = 64M
php_admin_value[post_max_size] = 70M
php_admin_value[max_file_uploads] = 1
php_admin_value[memory_limit] = 256M
php_admin_value[max_execution_time] = 600
CONF
cat >/etc/systemd/system/server-panel.service <<CONF
# Generato da install-panel.sh
[Unit]
Description=Server Panel (PHP-FPM $PHP_VER)
After=network.target

[Service]
Type=notify
ExecStart=/usr/sbin/php-fpm$PHP_VER --nodaemonize --fpm-config /etc/server-panel/php-fpm.conf
ExecReload=/bin/kill -USR2 \$MAINPID
RuntimeDirectory=server-panel
Restart=on-failure

[Install]
WantedBy=multi-user.target
CONF
# Elimina ogni giorno i resti dei caricamenti interrotti
cat >/etc/systemd/system/server-panel-files-cleanup.service <<CONF
# Generato da install-panel.sh
[Unit]
Description=Server Panel: pulizia dei caricamenti interrotti

[Service]
Type=oneshot
ExecStart=/bin/bash $SETUP_DIR/file-admin.sh cleanup
CONF
cat >/etc/systemd/system/server-panel-files-cleanup.timer <<CONF
# Generato da install-panel.sh
[Unit]
Description=Server Panel: pulizia giornaliera dei caricamenti interrotti

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
CONF
# Backup: ogni minuto accoda quelli scaduti ed esegue la coda, uno alla volta. Se un
# backup è in corso il timer non ne avvia un altro. Vedi backup-admin.sh
cat >/etc/systemd/system/server-backup.service <<CONF
# Generato da install-panel.sh
[Unit]
Description=Server Panel: backup di siti, database, app Docker e DNS
After=network-online.target mariadb.service docker.service
Wants=network-online.target
# Più «Esegui ora» di seguito non devono bloccare il servizio
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=/bin/bash $SETUP_DIR/backup-admin.sh worker
ExecStopPost=/bin/bash $SETUP_DIR/backup-admin.sh recover
# La durata massima di ogni backup è BACKUP_MAX_HOURS in server.conf
TimeoutStartSec=infinity
TimeoutStopSec=90
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
CONF
cat >/etc/systemd/system/server-backup.timer <<CONF
# Generato da install-panel.sh
[Unit]
Description=Server Panel: controllo ogni minuto dei backup pianificati

[Timer]
OnCalendar=*-*-* *:*:00
AccuracySec=5s

[Install]
WantedBy=timers.target
CONF
# Schedulazione: ogni minuto avvia gli script pianificati, ognuno in un servizio proprio. Vedi schedule-admin.sh
cat >/etc/systemd/system/server-schedule.service <<CONF
# Generato da install-panel.sh
[Unit]
Description=Server Panel: avvio degli script pianificati
After=network-online.target mariadb.service
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=/bin/bash $SETUP_DIR/schedule-admin.sh tick
CONF
cat >/etc/systemd/system/server-schedule.timer <<CONF
# Generato da install-panel.sh
[Unit]
Description=Server Panel: controllo ogni minuto degli script pianificati

[Timer]
OnCalendar=*-*-* *:*:00
AccuracySec=1s

[Install]
WantedBy=timers.target
CONF
# Utente senza privilegi degli script generali: la sua cartella è quella di lavoro
id server-tasks &>/dev/null || useradd --system --user-group --home-dir /var/lib/server-tasks --no-create-home --shell /usr/sbin/nologin server-tasks
install -d -m 750 -o server-tasks -g server-tasks /var/lib/server-tasks
install -d -m 700 /var/lib/server-backup /var/backups/pannello /var/lib/server-schedule
systemctl daemon-reload
systemctl enable --now server-panel-files-cleanup.timer server-backup.timer server-schedule.timer >/dev/null 2>&1
systemctl enable server-panel >/dev/null 2>&1
systemctl restart server-panel
systemctl is-active --quiet server-panel || die "Il servizio server-panel non è partito: journalctl -u server-panel"

SSL_DIR=/etc/ssl/server-panel
cert_text="$(openssl x509 -in "$SSL_DIR/cert.pem" -noout -text 2>/dev/null || true)"
if [[ "$cert_text" != *"IP Address:$PANEL_IP"* || "$cert_text" != *"CA:FALSE"* ]]; then
  install -d -m 755 "$SSL_DIR"
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
    -keyout "$SSL_DIR/key.pem" -out "$SSL_DIR/cert.pem" \
    -subj "/CN=$PANEL_IP/O=Server Panel" -addext "subjectAltName=IP:$PANEL_IP" -addext "basicConstraints=critical,CA:FALSE" 2>/dev/null
  chmod 600 "$SSL_DIR/key.pem"
  ok "Certificato autofirmato creato (valido 10 anni)"
fi

# -----------------------------------------------------------------------------
step "Pannello 5/6 Apache e firewall"
# -----------------------------------------------------------------------------
cat >/etc/apache2/sites-available/server-panel.conf <<CONF
# Generato da install-panel.sh - pannello di gestione
Listen $PANEL_IP:$PANEL_PORT https

<VirtualHost $PANEL_IP:$PANEL_PORT>
    ServerName $PANEL_IP
    DocumentRoot $PANEL_DIR/public
    SSLEngine on
    SSLCertificateFile    $SSL_DIR/cert.pem
    SSLCertificateKeyFile $SSL_DIR/key.pem
    ErrorLog  \${APACHE_LOG_DIR}/server-panel-error.log
    CustomLog \${APACHE_LOG_DIR}/server-panel-access.log combined
    # Le operazioni (es. certificati) possono richiedere tempo
    ProxyTimeout 600
    Header always set Strict-Transport-Security "max-age=31536000"

    <Directory $PANEL_DIR/public>
        Options -Indexes
        AllowOverride None
        Require ip $PANEL_ALLOWED_IPS
        DirectoryIndex index.php
        FallbackResource /index.php
        <FilesMatch "\.php$">
            SetHandler "proxy:unix:/run/server-panel/fpm.sock|fcgi://server-panel"
        </FilesMatch>
    </Directory>
</VirtualHost>
CONF
a2ensite -q server-panel >/dev/null
fcgi_guard
reload_apache
systemctl restart apache2
# Inoltri creati prima della 0.16.0: intestazioni non falsificabili e blocco degli anelli
proxy_headers_fix

if command -v ufw &>/dev/null && [[ "$(ufw status)" == *"Status: active"* ]]; then
  # Tolgo le vecchie regole del pannello prima di riscriverle (cambio di IP o porta)
  ufw_del_comment "Server Panel"
  for src in $PANEL_ALLOWED_IPS; do
    # Il traffico interno al server è sempre ammesso; un IPv6 non può raggiungere un
    # PANEL_IP IPv4 (e viceversa) e ufw rifiuterebbe la regola
    case "$src" in 127.*|::1|"$PANEL_IP") continue ;; esac
    if [[ "$src" == *:* && "$PANEL_IP" != *:* || "$src" != *:* && "$PANEL_IP" == *:* ]]; then continue; fi
    ufw allow from "$src" to "$PANEL_IP" port "$PANEL_PORT" proto tcp comment "Server Panel" >/dev/null
  done
  ok "Firewall: porta $PANEL_PORT aperta per $PANEL_ALLOWED_IPS"
fi

# -----------------------------------------------------------------------------
step "Pannello 6/6 Amministratore"
# -----------------------------------------------------------------------------
if [[ -z "$(cli list)" ]]; then
  cred="$(cli add "$PANEL_ADMIN_USER" --admin)"
  save_secret PANEL_ADMIN_USER "$PANEL_ADMIN_USER"
  save_secret PANEL_ADMIN_PASSWORD "${cred#*:}"
  ok "Creato l'utente $PANEL_ADMIN_USER (password in /root/.server-setup-secrets)"
else
  info "Utenti del pannello già presenti"
fi

cat <<SUM

  Pannello:  https://$PANEL_IP:$PANEL_PORT
  Accesso:   utente $PANEL_ADMIN_USER, password in /root/.server-setup-secrets
  Ammessi:   $PANEL_ALLOWED_IPS
  Il certificato è autofirmato: al primo accesso il browser chiede di accettarlo.

  Utenti del pannello da riga di comando:
    sudo -u panel php $PANEL_DIR/bin/panel-user.php add|passwd|del|list <utente>   (add --admin = amministratore)
  Autenticazione a due fattori: $(is_yes "$PANEL_MFA" && echo "attiva" || echo "SPENTA (PANEL_MFA)")
    sudo bash $SETUP_DIR/panel-admin.sh mfa-status | mfa-reset <utente> | users | make-admin <utente>

SUM
ok "Pannello pronto"
