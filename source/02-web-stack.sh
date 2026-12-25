#!/usr/bin/env bash
# =============================================================================
# 02-web-stack.sh - Apache + PHP-FPM (multi versione) + MariaDB + phpMyAdmin
# =============================================================================
# Uso:  sudo ./02-web-stack.sh
# Dopo l'installazione, i siti si creano con:  sudo ./add-site.sh <dominio> <host>
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"

require_root
require_debian
load_config

WEB_ROOT="${WEB_ROOT:-/home/web}"
NATIVE_PHP="$(debian_native_php)"
PHP_VERSIONS="${PHP_VERSIONS:-$NATIVE_PHP}"
PHP_DEFAULT_VERSION="${PHP_DEFAULT_VERSION:-${PHP_VERSIONS%% *}}"
PHPMYADMIN_ALIAS="${PHPMYADMIN_ALIAS:-/phpmyadmin}"
PHPMYADMIN_ALLOWED_IPS="${PHPMYADMIN_ALLOWED_IPS:-${ADMIN_ALLOWED_IPS:-}}"
DB_ADMIN_USER="${DB_ADMIN_USER:-dbadmin}"
# .htaccess nei siti: None (sicuro, predefinito) impedisce a un sito di dirottare
# il proprio PHP su un altro processo FPM (pannello o altri siti). All serve solo
# alle app che richiedono mod_rewrite via .htaccess (es. WordPress, Laravel).
WEB_ALLOWOVERRIDE="${WEB_ALLOWOVERRIDE:-None}"

if is_yes "${INSTALL_PANEL:-yes}"; then
  [[ -n "${PANEL_IP:-}" ]] || die "Imposta PANEL_IP in config/server.conf (oppure INSTALL_PANEL=\"no\")"
  ip_is_local "$PANEL_IP" || die "PANEL_IP $PANEL_IP non è configurato su nessuna interfaccia del server"
fi

[[ " $PHP_VERSIONS " == *" $PHP_DEFAULT_VERSION "* ]] \
  || die "PHP_DEFAULT_VERSION ($PHP_DEFAULT_VERSION) deve essere tra PHP_VERSIONS ($PHP_VERSIONS)"

# -----------------------------------------------------------------------------
step "1/7 Repository PHP"
# -----------------------------------------------------------------------------
need_sury=no
case "${USE_SURY_REPO:-auto}" in
  yes) need_sury=yes ;;
  no)  need_sury=no ;;
  *)   for v in $PHP_VERSIONS; do [[ "$v" != "$NATIVE_PHP" ]] && need_sury=yes; done ;;
esac

if [[ $need_sury == yes ]]; then
  if [[ ! -f /etc/apt/sources.list.d/php.sources ]]; then
    apt_install lsb-release ca-certificates curl
    curl -fsSLo /tmp/debsuryorg-archive-keyring.deb https://packages.sury.org/debsuryorg-archive-keyring.deb
    dpkg -i /tmp/debsuryorg-archive-keyring.deb >/dev/null
    rm -f /tmp/debsuryorg-archive-keyring.deb
    cat >/etc/apt/sources.list.d/php.sources <<CONF
Types: deb
URIs: https://packages.sury.org/php/
Suites: $DEBIAN_CODENAME
Components: main
Signed-By: /usr/share/keyrings/debsuryorg-archive-keyring.gpg
CONF
    APT_UPDATED=0
    ok "Repository Sury aggiunto"
  else
    info "Repository Sury già presente"
  fi
else
  info "Uso solo PHP $NATIVE_PHP incluso in Debian"
fi
apt_update

# -----------------------------------------------------------------------------
step "2/7 Apache"
# -----------------------------------------------------------------------------
apt_install apache2 ssl-cert zip
# Con PHP-FPM si usa mpm_event: mod_php (che richiede mpm_prefork) va disattivato.
# Viene richiamata anche dopo phpMyAdmin, che può installare mod_php come dipendenza.
use_mpm_event() {
  local m
  for m in /etc/apache2/mods-enabled/php*.load; do
    [[ -e "$m" ]] && a2dismod -q "$(basename "$m" .load)" >/dev/null
  done
  a2dismod -q mpm_prefork >/dev/null 2>&1 || true
  a2enmod -q mpm_event proxy_fcgi setenvif rewrite headers ssl http2 >/dev/null
  # Utili ma non indispensabili: non riattivati se disattivati dall'amministratore
  for m in expires remoteip; do
    [[ -e "/var/lib/apache2/module/disabled_by_admin/$m" ]] || a2enmod -q "$m" >/dev/null
  done
}
use_mpm_event
# Nasconde versione di Apache e sistema operativo
backup_file /etc/apache2/conf-available/security.conf
sed -i 's/^ServerTokens .*/ServerTokens Prod/; s/^ServerSignature .*/ServerSignature Off/' \
  /etc/apache2/conf-available/security.conf

# Directory condivisa per le verifiche Let's Encrypt (valida per tutti i siti)
mkdir -p "$ACME_ROOT/.well-known/acme-challenge"
cat >/etc/apache2/conf-available/letsencrypt-acme.conf <<CONF
# Generato da 02-web-stack.sh
Alias /.well-known/acme-challenge/ $ACME_ROOT/.well-known/acme-challenge/
<Directory "$ACME_ROOT/.well-known/acme-challenge/">
    Options None
    AllowOverride None
    Require all granted
</Directory>
CONF
a2enconf -q letsencrypt-acme

# Radice dei siti
install -d -m 755 "$WEB_ROOT"
cat >/etc/apache2/conf-available/web-root.conf <<CONF
# Generato da 02-web-stack.sh
<Directory "$WEB_ROOT">
    Options -Indexes +FollowSymLinks
    # AllowOverride None (predefinito): un .htaccess non può cambiare l'handler
    # PHP del sito. Con All un sito potrebbe eseguire il proprio codice su un
    # altro processo FPM (pannello = root, o altri siti). Vedi WEB_ALLOWOVERRIDE:
    # "All" viene limitato da fcgi_guard alle direttive ammesse (lib/web.sh).
    # Per un solo sito: add-site.sh <dominio> <host> --htaccess
    AllowOverride $WEB_ALLOWOVERRIDE
    Require all granted
</Directory>
CONF
a2enconf -q web-root
fcgi_guard

# Rotazione dei log dei siti
cat >/etc/logrotate.d/web-sites <<CONF
$WEB_ROOT/*/*/logs/*.log {
    weekly
    rotate 12
    missingok
    notifempty
    compress
    delaycompress
    sharedscripts
    su root adm
    postrotate
        systemctl reload apache2 >/dev/null 2>&1 || true
        for s in /run/php/php*-fpm.pid; do [ -f "\$s" ] && kill -USR1 "\$(cat "\$s")"; done
    endscript
}
CONF

systemctl enable apache2 >/dev/null 2>&1
ok "Apache installato (mpm_event + proxy_fcgi)"

# -----------------------------------------------------------------------------
step "3/7 PHP-FPM ($PHP_VERSIONS)"
# -----------------------------------------------------------------------------
for v in $PHP_VERSIONS; do
  pkgs=()
  for ext in $PHP_EXTENSIONS; do
    p="php$v-$ext"
    if apt-cache show "$p" &>/dev/null; then pkgs+=("$p"); else warn "Pacchetto $p non disponibile, salto"; fi
  done
  [[ " ${pkgs[*]} " == *" php$v-fpm "* ]] || die "php$v-fpm non disponibile: controlla PHP_VERSIONS"
  apt_install "${pkgs[@]}"

  ini="/etc/php/$v/fpm/conf.d/90-server-setup.ini"
  cat >"$ini" <<CONF
; Generato da 02-web-stack.sh
expose_php = Off
memory_limit = 256M
upload_max_filesize = 64M
post_max_size = 64M
max_execution_time = 120
date.timezone = ${TIMEZONE:-Europe/Rome}
; open_basedir di base per il processo FPM predefinito (sito di default e
; phpMyAdmin). I pool dei siti e del pannello lo sostituiscono con le proprie
; cartelle; questo vale solo per chi non lo sovrascrive. Serve a limitare i
; danni se un sito (con AllowOverride All) dirotta una richiesta su questo
; processo: non potrebbe leggere /etc, /home/web o altri percorsi di sistema.
open_basedir = /var/www/:/usr/share/php/:/usr/share/phpmyadmin/:/etc/phpmyadmin/:/var/lib/phpmyadmin/:/var/lib/php/:/tmp/:/proc/
CONF
  systemctl enable "php$v-fpm" >/dev/null 2>&1
  systemctl restart "php$v-fpm"
  ok "PHP $v installato"
done

# Versione predefinita: CLI e handler globale (usato da phpMyAdmin e sito di default)
update-alternatives --set php "/usr/bin/php$PHP_DEFAULT_VERSION" >/dev/null 2>&1 || true
for v in $(php_installed_versions); do a2disconf -q "php$v-fpm" 2>/dev/null || true; done
a2enconf -q "php$PHP_DEFAULT_VERSION-fpm"
ok "PHP predefinito: $PHP_DEFAULT_VERSION"

# -----------------------------------------------------------------------------
step "4/7 MariaDB"
# -----------------------------------------------------------------------------
apt_install mariadb-server mariadb-client
systemctl enable mariadb >/dev/null 2>&1
systemctl start mariadb

# Equivalente non interattivo di mysql_secure_installation.
# root resta con autenticazione unix_socket (accesso solo da root di sistema).
mariadb <<SQL
DELETE FROM mysql.global_priv WHERE User='';
DELETE FROM mysql.global_priv WHERE User='root' AND Host NOT IN ('localhost','127.0.0.1','::1');
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
FLUSH PRIVILEGES;
SQL

# Utente amministratore per phpMyAdmin
if [[ -n "$DB_ADMIN_USER" ]]; then
  if [[ -z "$(mariadb -N -e "SELECT 1 FROM mysql.user WHERE User='$DB_ADMIN_USER' AND Host='localhost'")" ]]; then
    dbpw="$(random_password 24)"
    mariadb -e "CREATE USER '$DB_ADMIN_USER'@'localhost' IDENTIFIED BY '$dbpw';
                GRANT ALL PRIVILEGES ON *.* TO '$DB_ADMIN_USER'@'localhost' WITH GRANT OPTION;
                FLUSH PRIVILEGES;"
    save_secret "DB_ADMIN_USER" "$DB_ADMIN_USER"
    save_secret "DB_ADMIN_PASSWORD" "$dbpw"
    ok "Creato utente MariaDB $DB_ADMIN_USER (password in /root/.server-setup-secrets)"
  else
    info "Utente MariaDB $DB_ADMIN_USER già presente"
  fi
fi
ok "MariaDB pronto ($(mariadb -N -e 'SELECT VERSION()'))"
# Accesso dall'esterno (DB_REMOTE): ascolto in rete, TLS e firewall
if is_yes "${DB_REMOTE:-no}" || [[ -f /etc/mysql/mariadb.conf.d/90-server-setup-remote.cnf ]]; then
  bash "$BASE/db-admin.sh" remote-setup
fi

# -----------------------------------------------------------------------------
step "5/7 phpMyAdmin"
# -----------------------------------------------------------------------------
if is_yes "${INSTALL_PHPMYADMIN:-yes}"; then
  # Nessun database di controllo, nessuna riconfigurazione automatica del web server
  debconf-set-selections <<SEL
phpmyadmin phpmyadmin/dbconfig-install boolean false
phpmyadmin phpmyadmin/reconfigure-webserver multiselect
SEL
  apt_install phpmyadmin
  use_mpm_event

  # blowfish_secret per i cookie di sessione
  pma_local=/etc/phpmyadmin/conf.d/90-server-setup.php
  if [[ ! -f "$pma_local" ]]; then
    cat >"$pma_local" <<CONF
<?php
// Generato da 02-web-stack.sh
\$cfg['blowfish_secret'] = '$(random_password 32)';
\$cfg['LoginCookieValidity'] = 3600;
\$cfg['TempDir'] = '/var/lib/phpmyadmin/tmp';
CONF
    chown root:www-data "$pma_local"; chmod 640 "$pma_local"
  fi

  if [[ -n "$PHPMYADMIN_ALLOWED_IPS" ]]; then pma_require="Require ip $PHPMYADMIN_ALLOWED_IPS"; else pma_require="Require all granted"; fi
  cat >/etc/apache2/conf-available/phpmyadmin-fpm.conf <<CONF
# Generato da 02-web-stack.sh - phpMyAdmin servito da PHP-FPM $PHP_DEFAULT_VERSION
Alias $PHPMYADMIN_ALIAS /usr/share/phpmyadmin
<Directory /usr/share/phpmyadmin>
    Options SymLinksIfOwnerMatch
    DirectoryIndex index.php
    AllowOverride None
    $pma_require
    <FilesMatch "\.php$">
        SetHandler "proxy:unix:/run/php/php$PHP_DEFAULT_VERSION-fpm.sock|fcgi://localhost"
    </FilesMatch>
</Directory>
<Directory /usr/share/phpmyadmin/templates>
    Require all denied
</Directory>
<Directory /usr/share/phpmyadmin/libraries>
    Require all denied
</Directory>
CONF
  a2disconf -q phpmyadmin 2>/dev/null || true
  a2enconf -q phpmyadmin-fpm
  ok "phpMyAdmin disponibile su $PHPMYADMIN_ALIAS"
else
  info "phpMyAdmin non installato (INSTALL_PHPMYADMIN=no)"
fi

# -----------------------------------------------------------------------------
step "6/7 Firewall"
# -----------------------------------------------------------------------------
if command -v ufw &>/dev/null && [[ "$(ufw status)" == *"Status: active"* ]]; then
  ufw allow 80/tcp  comment "HTTP"  >/dev/null
  ufw allow 443/tcp comment "HTTPS" >/dev/null
  ok "Porte 80 e 443 aperte"
else
  info "ufw non attivo: nessuna regola aggiunta"
fi

reload_apache
systemctl restart apache2

# Pannello web: controllo subito l'IP, così un errore non arriva a metà installazione
if is_yes "${INSTALL_PANEL:-yes}"; then
  bash "$BASE/panel/install-panel.sh" || die "Installazione del pannello non riuscita"
fi

# -----------------------------------------------------------------------------
step "7/7 Riepilogo"
# -----------------------------------------------------------------------------
ip="$(primary_ip)"
cat <<SUM

  Apache:      http://${ip:-<ip-server>}/
  PHP:         $PHP_VERSIONS (predefinito $PHP_DEFAULT_VERSION)
  MariaDB:     root via 'sudo mariadb', amministratore '$DB_ADMIN_USER'
SUM
is_yes "${INSTALL_PANEL:-yes}" && echo "  Pannello:    https://$PANEL_IP:${PANEL_PORT:-8085}  (utente ${PANEL_ADMIN_USER:-admin})"
is_yes "${INSTALL_PHPMYADMIN:-yes}" && echo "  phpMyAdmin:  http://${ip:-<ip-server>}$PHPMYADMIN_ALIAS  (utente $DB_ADMIN_USER)"
cat <<SUM
  Credenziali: /root/.server-setup-secrets

  Per creare un sito:
    sudo $BASE/add-site.sh esempio.it www --ssl --db

SUM
ok "Script 2 completato. Log: $LOG_FILE"
