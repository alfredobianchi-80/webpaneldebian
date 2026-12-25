#!/usr/bin/env bash
# =============================================================================
# add-site.sh - Crea (o aggiorna) un sito Apache + PHP-FPM
# =============================================================================
# Uso: sudo ./add-site.sh <dominio> <host> [opzioni]
#
#   <dominio>        es. esempio.it
#   <host>           es. www, blog, shop  ->  www.esempio.it
#
# Opzioni:
#   --php X.Y        versione PHP del sito (default: PHP_DEFAULT_VERSION)
#   --no-php         sito solo statico
#   --alias NOME     ServerAlias aggiuntivo (ripetibile). Per host "www"
#                    il dominio nudo (esempio.it) viene aggiunto in automatico.
#   --no-alias       rimuove gli alias aggiuntivi salvati in precedenza
#   --ssl            richiede un certificato Let's Encrypt e attiva HTTPS
#   --ssl-self       attiva HTTPS con un certificato autofirmato creato qui
#                    (siti interni o di prova: il browser mostra un avviso)
#   --renew-cert     ricrea il certificato autofirmato
#   --no-ssl         torna al solo HTTP
#   --db             crea database e utente MariaDB dedicati
#   --proxy PORTA    inoltra il sito a un'app in ascolto su 127.0.0.1:PORTA
#                    (es. un container Docker); il sito non usa PHP
#   --no-proxy       toglie l'inoltro (il sito torna a servire httpdocs)
#   --docroot PERCORSO  radice del sito dentro httpdocs (es. public, web/app):
#                    Apache serve httpdocs/PERCORSO, PHP può comunque leggere
#                    tutto httpdocs. "--docroot /" torna a httpdocs.
#   --htaccess       Apache legge i file .htaccess del sito (solo le direttive
#                    ammesse, vedi HTACCESS_DIRECTIVES in lib/web.sh)
#   --no-htaccess    i file .htaccess vengono ignorati (predefinito, salvo
#                    WEB_ALLOWOVERRIDE in server.conf)
#
# Struttura creata:
#   $WEB_ROOT/<dominio>/<host>/httpdocs   file del sito (radice, se non c'è --docroot)
#   $WEB_ROOT/<dominio>/<host>/logs       log Apache e PHP
#   $WEB_ROOT/<dominio>/<host>/tmp        file temporanei e sessioni PHP
#
# Lo script si può rilanciare sullo stesso sito, per esempio per cambiare
# versione PHP o aggiungere --ssl: i contenuti di httpdocs non vengono toccati.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

require_root
load_config
. /etc/os-release; DEBIAN_VERSION="${VERSION_ID:-0}"

# ---------- Argomenti --------------------------------------------------------
[[ $# -ge 2 ]] || usage 1
DOMAIN="${1,,}"; HOST="${2,,}"; shift 2
PHP_VER="${PHP_DEFAULT_VERSION:-$(debian_native_php)}"
USE_PHP=yes; WANT_DB=no; ALIASES=()
PHP_SET=no; ALIAS_SET=no; PROXY_PORT=""; PROXY_SET=no; SSL_MODE=""; RENEW_SELF=no
ROOT_SUB=""; ROOT_SET=no; HTACCESS=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --php)    PHP_VER="${2:?manca la versione}"; USE_PHP=yes; PHP_SET=yes; shift ;;
    --no-php) USE_PHP=no; PHP_SET=yes ;;
    --alias)  ALIASES+=("${2,,}"); ALIAS_SET=yes; shift ;;
    --no-alias) ALIASES=(); ALIAS_SET=yes ;;
    --ssl)    SSL_MODE=le ;;
    --ssl-self) SSL_MODE=self ;;
    --no-ssl) SSL_MODE=no ;;
    --renew-cert) RENEW_SELF=yes ;;
    --db)     WANT_DB=yes ;;
    --proxy)  PROXY_PORT="${2:?manca la porta}"; PROXY_SET=yes; shift ;;
    --no-proxy) PROXY_PORT=""; PROXY_SET=yes ;;
    --docroot) ROOT_SUB="${2?manca il percorso}"; ROOT_SET=yes; shift ;;
    --htaccess)    HTACCESS=yes ;;
    --no-htaccess) HTACCESS=no ;;
    -h|--help) usage 0 ;;
    *) die "Opzione sconosciuta: $1" ;;
  esac
  shift
done

valid_domain "$DOMAIN" || die "Dominio non valido: $DOMAIN"
if [[ -n "$PROXY_PORT" ]]; then
  [[ "$PROXY_PORT" =~ ^[0-9]{1,5}$ && $PROXY_PORT -ge 1 && $PROXY_PORT -le 65535 ]] || die "Porta non valida: $PROXY_PORT"
  [[ $PHP_SET == no ]] || die "--proxy non si usa insieme a --php o --no-php"
fi
valid_host "$HOST"     || die "Host non valido: $HOST"
# Radice dentro httpdocs: percorso relativo, senza ".." e senza caratteri strani
ROOT_SUB="${ROOT_SUB#/}"; ROOT_SUB="${ROOT_SUB%/}"
if [[ -n "$ROOT_SUB" ]]; then
  [[ "$ROOT_SUB" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ && "/$ROOT_SUB/" != */../* && "/$ROOT_SUB/" != */./* ]] \
    || die "Radice non valida: $ROOT_SUB (percorso dentro httpdocs, es. public)"
fi
FQDN="$HOST.$DOMAIN"

# Sito già esistente: le opzioni non indicate restano quelle salvate
META="$(site_meta_file "$FQDN")"
META_CREATED="$(date '+%F %T')"; META_ENABLED=yes; META_DB=""; META_MOD_PHP=""; META_MOD_APACHE=""
if [[ -f "$META" ]]; then
  META_CREATED="$(site_meta_get "$FQDN" CREATED)"
  META_ENABLED="$(site_meta_get "$FQDN" ENABLED)"; META_ENABLED="${META_ENABLED:-yes}"
  META_DB="$(site_meta_get "$FQDN" DB)"
  # Moduli richiesti dal sito (impostati con site-ctl.sh modules)
  META_MOD_PHP="$(site_meta_get "$FQDN" MODULES_PHP)"; META_MOD_APACHE="$(site_meta_get "$FQDN" MODULES_APACHE)"
  if [[ -z "$SSL_MODE" ]]; then
    case "$(site_meta_get "$FQDN" SSL)" in yes) SSL_MODE=le ;; self) SSL_MODE=self ;; esac
  fi
  if [[ $PHP_SET == no ]]; then
    old_php="$(site_meta_get "$FQDN" PHP)"
    if [[ "$old_php" == "no" ]]; then USE_PHP=no; elif [[ -n "$old_php" ]]; then PHP_VER="$old_php"; fi
  fi
  # --php su un sito con inoltro toglie l'inoltro
  [[ $PROXY_SET == no && $PHP_SET == no ]] && PROXY_PORT="$(site_meta_get "$FQDN" PROXY)"
  [[ $ROOT_SET == yes ]] || ROOT_SUB="$(site_meta_get "$FQDN" DOCROOT)"
  [[ -n "$HTACCESS" ]] || HTACCESS="$(site_meta_get "$FQDN" HTACCESS)"
  old_alias="$(site_meta_get "$FQDN" ALIASES_EXTRA)"
  if [[ $ALIAS_SET == no && -n "$old_alias" ]]; then read -r -a ALIASES <<<"$old_alias"; fi
fi
ALIASES_EXTRA="${ALIASES[*]}"
[[ "$HOST" == "www" ]] && ALIASES=("$DOMAIN" "${ALIASES[@]}")
for a in "${ALIASES[@]}"; do valid_domain "$a" || die "Alias non valido: $a"; done

[[ -n "$PROXY_PORT" ]] && USE_PHP=no
if [[ $USE_PHP == yes ]]; then
  [[ -d "/etc/php/$PHP_VER/fpm" ]] || die "PHP $PHP_VER non installato. Installate: $(php_installed_versions | xargs)"
fi

SITE_DIR="$WEB_ROOT/$DOMAIN/$HOST"
HTTPDOCS="$SITE_DIR/httpdocs"
DOCROOT="$HTTPDOCS${ROOT_SUB:+/$ROOT_SUB}"
LOGDIR="$SITE_DIR/logs"
TMPDIR_SITE="$SITE_DIR/tmp"
SUSER="$(site_user "$DOMAIN")"
VHOST="/etc/apache2/sites-available/$FQDN.conf"
SOCK="/run/php/$FQDN.sock"
CERT_DIR="/etc/letsencrypt/live/$FQDN"

step "Sito $FQDN"

# ---------- Utente e directory ----------------------------------------------
# Conflitto di nomi: domini diversi possono dare lo stesso utente di sistema
# (. e - diventano _ e il nome è troncato a 32 caratteri). Se $SUSER esiste già
# con una home diversa, è di un altro dominio: mi fermo, altrimenti due clienti
# diversi condividerebbero utente, file e processi PHP.
if id "$SUSER" &>/dev/null; then
  cur_home="$(getent passwd "$SUSER" | cut -d: -f6)"
  [[ "$cur_home" == "$WEB_ROOT/$DOMAIN" ]] \
    || die "Conflitto: l'utente di sistema $SUSER è già di un altro dominio ($cur_home). Usa un dominio che non collida (. e - diventano _, nome troncato a 32 caratteri)."
else
  useradd --system --home-dir "$WEB_ROOT/$DOMAIN" --no-create-home \
          --shell /usr/sbin/nologin --user-group "$SUSER"
  ok "Creato utente di sistema $SUSER per $DOMAIN"
fi

install -d -m 755 -o root -g root "$WEB_ROOT/$DOMAIN"
install -d -m 755 -o root -g root "$SITE_DIR"
# httpdocs: scrive il sito (utente PHP), legge Apache (gruppo www-data)
install -d -m 2750 -o "$SUSER" -g www-data "$HTTPDOCS"
if [[ -n "$ROOT_SUB" ]]; then
  # Radice personalizzata: creata se manca; nessun collegamento che esca da httpdocs
  if [[ ! -d "$DOCROOT" ]]; then
    p="$HTTPDOCS"
    IFS=/ read -r -a parts <<<"$ROOT_SUB"
    for part in "${parts[@]}"; do
      p="$p/$part"
      [[ -d "$p" ]] || install -d -m 2750 -o "$SUSER" -g www-data -- "$p"
    done
    ok "Creata la radice $DOCROOT"
  fi
  real="$(realpath -e -- "$DOCROOT")"
  [[ "$real" == "$HTTPDOCS"/* ]] || die "La radice $DOCROOT esce da httpdocs"
fi
# logs: la cartella è di root (il sito non deve possederla). Apache apre
# access.log/error.log come root: se il sito possedesse la cartella, potrebbe
# sostituire un log con un link simbolico e far scrivere a root file arbitrari.
install -d -m 750 -o root -g adm "$LOGDIR"
install -d -m 700 -o "$SUSER" -g "$SUSER" "$TMPDIR_SITE"

if [[ -z "$(ls -A "$DOCROOT")" ]]; then
  if [[ $USE_PHP == yes ]]; then
    cat >"$DOCROOT/index.php" <<HTML
<!doctype html><html lang="it"><meta charset="utf-8"><title>$FQDN</title>
<h1>$FQDN</h1><p>Sito attivo. PHP <?= PHP_VERSION ?></p></html>
HTML
  else
    cat >"$DOCROOT/index.html" <<HTML
<!doctype html><html lang="it"><meta charset="utf-8"><title>$FQDN</title>
<h1>$FQDN</h1><p>Sito attivo.</p></html>
HTML
  fi
  chown "$SUSER:www-data" "$DOCROOT"/index.*
  chmod 640 "$DOCROOT"/index.*
fi
ok "Directory pronte in $SITE_DIR"

# ---------- Pool PHP-FPM -----------------------------------------------------
# Un pool per sito: processo con l'utente del dominio e open_basedir limitato
for v in $(php_installed_versions); do
  if [[ -f "/etc/php/$v/fpm/pool.d/$FQDN.conf" && ( $USE_PHP == no || $v != "$PHP_VER" ) ]]; then
    rm -f "/etc/php/$v/fpm/pool.d/$FQDN.conf"
    systemctl reload "php$v-fpm"
    info "Rimosso pool da PHP $v"
  fi
done

if [[ $USE_PHP == yes ]]; then
  cat >"/etc/php/$PHP_VER/fpm/pool.d/$FQDN.conf" <<CONF
; Generato da add-site.sh - $(date '+%F %T')
[$FQDN]
user  = $SUSER
group = $SUSER
listen = $SOCK
listen.owner = www-data
listen.group = www-data
listen.mode  = 0660

pm = ondemand
pm.max_children = 10
pm.process_idle_timeout = 30s
pm.max_requests = 500

chdir = /
php_admin_value[open_basedir]   = $HTTPDOCS/:$TMPDIR_SITE/:/usr/share/php/
php_admin_value[upload_tmp_dir] = $TMPDIR_SITE
php_admin_value[session.save_path] = $TMPDIR_SITE
php_admin_value[sys_temp_dir]   = $TMPDIR_SITE
php_admin_value[error_log]      = $LOGDIR/php_error.log
php_admin_flag[log_errors]      = on
php_admin_value[disable_functions] = exec,passthru,shell_exec,system,proc_open,popen,pcntl_exec,proc_nice,proc_terminate,proc_get_status,dl
CONF
  # Il log degli errori PHP è scritto dall'utente del sito, ma la cartella logs
  # è di root: va creato qui con il proprietario giusto (logrotate poi lo ricrea
  # mantenendo lo stesso proprietario a ogni rotazione).
  [[ -f "$LOGDIR/php_error.log" ]] || install -m 640 -o "$SUSER" -g adm /dev/null "$LOGDIR/php_error.log"
  systemctl reload "php$PHP_VER-fpm"
  ok "Pool PHP-FPM $PHP_VER attivo ($SOCK)"
fi

# ---------- Certificato -----------------------------------------------------
# SSL_MODE: le (Let's Encrypt), self (autofirmato), no (solo HTTP).
# CUR_MODE è il certificato usato ora nel vhost: per Let's Encrypt prima si
# pubblica il vhost HTTP (serve per la verifica), poi si chiede il certificato.
SELF_DIR="$(self_cert_dir "$FQDN")"
if [[ -z "$SSL_MODE" ]]; then
  SSL_MODE=no; [[ -f "$CERT_DIR/fullchain.pem" ]] && SSL_MODE=le
fi
[[ $RENEW_SELF == yes && $SSL_MODE != self ]] && die "--renew-cert vale solo per i certificati autofirmati"
CUR_MODE=no
case "$SSL_MODE" in
  le)
    if [[ -f "$CERT_DIR/fullchain.pem" ]]; then CUR_MODE=le
    elif [[ -f "$SELF_DIR/cert.pem" ]]; then CUR_MODE=self; fi ;;
  self)
    if self_signed_cert "$FQDN" "$RENEW_SELF" "$FQDN" "${ALIASES[@]}"; then
      ok "Certificato autofirmato creato (scade il $(self_cert_expiry "$FQDN"))"
    fi
    CUR_MODE=self ;;
esac

alias_line=""
[[ ${#ALIASES[@]} -gt 0 ]] && alias_line="    ServerAlias ${ALIASES[*]}"

php_block=""
if [[ $USE_PHP == yes ]]; then
  php_block="    <FilesMatch \"\\.php\$\">
        SetHandler \"proxy:unix:$SOCK|fcgi://$FQDN\"
    </FilesMatch>
    DirectoryIndex index.php index.html"
fi

proxy_block=""
if [[ -n "$PROXY_PORT" ]]; then
  a2enmod -q proxy proxy_http headers >/dev/null
  proxy_block="    # Inoltro all'app su 127.0.0.1:$PROXY_PORT (la verifica Let's Encrypt resta locale)
    ProxyPreserveHost On
    ProxyTimeout 300
    ProxyPass /.well-known/acme-challenge/ !
    ProxyPass / http://127.0.0.1:$PROXY_PORT/ upgrade=websocket
    ProxyPassReverse / http://127.0.0.1:$PROXY_PORT/"
fi

# .htaccess: vuoto = come impostato per tutto il server (WEB_ALLOWOVERRIDE)
htaccess_block=""
case "$HTACCESS" in
  yes) fcgi_guard
       htaccess_block="    <Directory \"$HTTPDOCS\">
$(htaccess_rules "        ")
    </Directory>" ;;
  no)  htaccess_block="    <Directory \"$HTTPDOCS\">
        AllowOverride None
        AllowOverrideList None
    </Directory>" ;;
esac

write_vhost() {
  {
    echo "# Generato da add-site.sh - $(date '+%F %T')"
    echo "# PHP: $([[ $USE_PHP == yes ]] && echo "$PHP_VER" || echo "no")"
    echo "<VirtualHost *:80>"
    echo "    ServerName $FQDN"
    [[ -n "$alias_line" ]] && echo "$alias_line"
    echo "    DocumentRoot $DOCROOT"
    echo "    ErrorLog  $LOGDIR/error.log"
    echo "    CustomLog $LOGDIR/access.log combined"
    if [[ $CUR_MODE != no ]]; then
      echo "    RewriteEngine On"
      echo "    RewriteCond %{REQUEST_URI} !^/\\.well-known/acme-challenge/"
      echo "    RewriteRule ^ https://%{HTTP_HOST}%{REQUEST_URI} [R=301,L]"
    else
      [[ -n "$htaccess_block" ]] && echo "$htaccess_block"
      [[ -n "$php_block" ]] && echo "$php_block"
      [[ -n "$proxy_block" ]] && echo "$proxy_block"
    fi
    echo "</VirtualHost>"
    if [[ $CUR_MODE != no ]]; then
      echo
      echo "<VirtualHost *:443>"
      echo "    ServerName $FQDN"
      [[ -n "$alias_line" ]] && echo "$alias_line"
      echo "    DocumentRoot $DOCROOT"
      echo "    ErrorLog  $LOGDIR/error.log"
      echo "    CustomLog $LOGDIR/access.log combined"
      echo "    Protocols h2 http/1.1"
      echo "    SSLEngine on"
      if [[ $CUR_MODE == le ]]; then
        echo "    SSLCertificateFile    $CERT_DIR/fullchain.pem"
        echo "    SSLCertificateKeyFile $CERT_DIR/privkey.pem"
        echo "    Header always set Strict-Transport-Security \"max-age=31536000\""
      else
        echo "    # Certificato autofirmato (add-site.sh --ssl-self)"
        echo "    SSLCertificateFile    $SELF_DIR/cert.pem"
        echo "    SSLCertificateKeyFile $SELF_DIR/key.pem"
      fi
      [[ -n "$htaccess_block" ]] && echo "$htaccess_block"
      [[ -n "$php_block" ]] && echo "$php_block"
      if [[ -n "$proxy_block" ]]; then
        echo "$proxy_block"
        echo "    RequestHeader set X-Forwarded-Proto \"https\""
      fi
      echo "</VirtualHost>"
    fi
  } >"$VHOST"
}

backup_file "$VHOST"
write_vhost
if [[ $META_ENABLED == yes ]]; then a2ensite -q "$FQDN" >/dev/null; else warn "Sito sospeso: configurazione aggiornata ma non attivata"; fi
reload_apache
ok "Virtual host HTTP attivo"

if [[ $SSL_MODE == le && $CUR_MODE != le ]]; then
  request_certificate "$FQDN" "$FQDN" "${ALIASES[@]}"
  CUR_MODE=le
  write_vhost
  reload_apache
  ok "HTTPS attivo con Let's Encrypt e redirect da HTTP"
elif [[ $CUR_MODE == le ]]; then
  info "Certificato Let's Encrypt presente: HTTPS attivo"
elif [[ $CUR_MODE == self ]]; then
  ok "HTTPS attivo con certificato autofirmato e redirect da HTTP"
fi
# Il certificato autofirmato non serve più se il sito usa Let's Encrypt o solo HTTP
if [[ $CUR_MODE != self && -d "$SELF_DIR" ]]; then
  rm -rf "${SELF_DIR:?}"
  info "Certificato autofirmato rimosso"
fi

# ---------- Database --------------------------------------------------------
if [[ $WANT_DB == yes ]]; then
  DBN="$(db_name_for "$FQDN")"
  DBU="${DBN:0:32}"
  # Nel GRANT i caratteri _ e % sono jolly anche tra backtick: li proteggo, così
  # l'utente accede solo al proprio database e non ad altri con nome simile.
  DBN_G="${DBN//_/\\_}"
  # Conflitto: se l'utente MariaDB esiste già ma il database no, il nome utente
  # (troncato a 32 caratteri) collide con quello di un altro database.
  if [[ -z "$(mariadb -N -e "SELECT SCHEMA_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$DBN'")" \
        && -n "$(mariadb -N -e "SELECT 1 FROM mysql.user WHERE User='$DBU' AND Host='localhost'")" ]]; then
    die "Conflitto: l'utente MariaDB $DBU è già di un altro database (il nome viene troncato a 32 caratteri). Accorcia host o dominio."
  fi
  if [[ -n "$(mariadb -N -e "SELECT SCHEMA_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$DBN'")" ]]; then
    info "Database $DBN già esistente"
  else
    dbpw="$(random_password 24)"
    mariadb -e "CREATE DATABASE \`$DBN\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
                CREATE USER IF NOT EXISTS '$DBU'@'localhost' IDENTIFIED BY '$dbpw';
                GRANT ALL PRIVILEGES ON \`$DBN_G\`.* TO '$DBU'@'localhost';
                FLUSH PRIVILEGES;"
    cred="$SITE_DIR/db-credentials.txt"
    printf 'DB_NAME=%s\nDB_USER=%s\nDB_PASSWORD=%s\nDB_HOST=localhost\n' "$DBN" "$DBU" "$dbpw" >"$cred"
    chown root:root "$cred"; chmod 600 "$cred"
    ok "Database $DBN creato (credenziali in $cred)"
  fi
  # DB è un elenco: il sito può avere altri database (db-admin.sh db-add --site)
  [[ " $META_DB " == *" $DBN "* ]] || META_DB="$(echo "$META_DB $DBN" | xargs)"
fi

# ---------- Dati del sito (letti anche dal pannello web) ----------------------
site_meta_write "$FQDN" \
  DOMAIN "$DOMAIN" HOST "$HOST" FQDN "$FQDN" \
  PHP "$([[ $USE_PHP == yes ]] && echo "$PHP_VER" || echo no)" \
  SSL "$(case $CUR_MODE in le) echo yes ;; self) echo self ;; *) echo no ;; esac)" \
  SSL_EXPIRES "$([[ $CUR_MODE == self ]] && date -d "$(self_cert_expiry "$FQDN")" +%F || true)" ALIASES_EXTRA "$ALIASES_EXTRA" ALIASES "${ALIASES[*]}" \
  DB "$META_DB" DOCROOT "$ROOT_SUB" PROXY "$PROXY_PORT" ENABLED "$META_ENABLED" USER "$SUSER" SITE_DIR "$SITE_DIR" \
  MODULES_PHP "$META_MOD_PHP" MODULES_APACHE "$META_MOD_APACHE" HTACCESS "$HTACCESS" \
  CREATED "$META_CREATED" UPDATED "$(date '+%F %T')"

# ---------- Record DNS (se le zone sono gestite dal server DNS di questo server)
if is_yes "${DNS_AUTO_RECORDS:-yes}" && [[ -f /etc/powerdns/pdns.d/gmysql.conf && -f "$BASE/dns-admin.sh" ]]; then
  bash "$BASE/dns-admin.sh" zone-sync-all --quiet || warn "Record DNS non aggiornati: usa dns-admin.sh zone-sync"
fi

# ---------- Riepilogo -------------------------------------------------------
proto=$([[ $CUR_MODE != no ]] && echo https || echo http)
cat <<SUM

  URL:        $proto://$FQDN/  ${ALIASES[*]:+(alias: ${ALIASES[*]})}
  Radice:     $DOCROOT
  Log:        $LOGDIR
  Utente:     $SUSER
  .htaccess:  $([[ "${HTACCESS:-$(htaccess_default)}" == yes ]] && echo "letti" || echo "ignorati")
  PHP:        $([[ $USE_PHP == yes ]] && echo "$PHP_VER" || echo "disattivato")
  HTTPS:      $(case $CUR_MODE in le) echo "Let's Encrypt" ;; self) echo "autofirmato ($SELF_DIR)" ;; *) echo "no" ;; esac)
$([[ -n "$PROXY_PORT" ]] && echo "  Inoltro:    http://127.0.0.1:$PROXY_PORT/")

SUM
