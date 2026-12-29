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
#   --port PORTA     porta del sito al posto di 80 e 443, tra quelle ammesse (sys-admin.sh
#                    port-list). La porta 80 rimanda a quella scelta. --port 0: porte normali
#   --kind TIPO      tipo del sito: web, port (come --proxy), reverse, balancer, failover
#
# Opzioni di reverse, balancer e failover (quelle non indicate restano salvate):
#   --server URL[=PESO]  server collegato (ripetibile, in ordine), es.
#                    http://192.168.1.20:8080 oppure, con un peso, http://192.168.1.21=2
#   --rule AZIONE DA A   regola di rewrite (ripetibile): rewrite, 301 o 302.
#                    Un * in fondo è il resto del percorso: --rule rewrite '/vecchio/*' '/nuovo/*'
#   --no-rules       toglie tutte le regole
#   --check PAGINA   pagina che indica se un server funziona, es. /salute (- = solo collegamento)
#   --check-every N  secondi tra due controlli (da 5 a 300, predefinito 10)
#   --send-host site|server  nome inviato ai server: quello del sito (predefinito) o il loro
#   --tls verify|pin certificati dei server https: verify = di un'autorità riconosciuta e con
#                    il nome del server; pin = autofirmato, accettato per impronta
#   --sticky | --no-sticky   balancer: ogni visitatore resta sullo stesso server (predefinito)
#   --allow-public   ammette server con indirizzo pubblico (--private-only: solo rete interna)
#   --spec FILE      tutte queste impostazioni da un file (- = stdin), formato in lib/proxy.sh
#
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
# shellcheck source=lib/proxy.sh
source "$BASE/lib/proxy.sh"
# shellcheck source=lib/ports.sh
source "$BASE/lib/ports.sh"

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
SITE_PORT=""; PORT_SET=no; SITE_PROTO=""
KIND=""; SPEC_SRC=""; O_SERVERS=(); O_RULES=(); O_NORULES=no; O_LINES=(); O_CHECK=""; O_EVERY=""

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
    --proxy)  PROXY_PORT="${2:?manca la porta}"; PROXY_SET=yes; KIND=port; shift ;;
    --no-proxy) PROXY_PORT=""; PROXY_SET=yes; KIND=web ;;
    --port)   SITE_PORT="${2:?manca la porta}"; PORT_SET=yes; shift ;;
    --kind)   KIND="${2:?manca il tipo}"; shift ;;
    --server) O_SERVERS+=("${2:?manca il server}"); shift ;;
    --rule)   [[ $# -ge 4 ]] || die "--rule richiede azione, da, a"; O_RULES+=("$2"$'\t'"$3"$'\t'"$4"); shift 3 ;;
    --no-rules) O_NORULES=yes ;;
    --check)  O_CHECK="${2:?manca la pagina}"; shift ;;
    --check-every) O_EVERY="${2:?mancano i secondi}"; shift ;;
    --send-host) O_LINES+=("host"$'\t'"${2:?manca il valore}"); shift ;;
    --tls)    O_LINES+=("tls"$'\t'"${2:?manca il valore}"); shift ;;
    --sticky) O_LINES+=("sticky"$'\tyes') ;;
    --no-sticky) O_LINES+=("sticky"$'\tno') ;;
    --allow-public) O_LINES+=("public"$'\tyes') ;;
    --private-only) O_LINES+=("public"$'\tno') ;;
    --spec)   SPEC_SRC="${2:?manca il file}"; shift ;;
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
  [[ "$PROXY_PORT" =~ ^[1-9][0-9]{0,4}$ && $PROXY_PORT -le 65535 ]] || die "Porta non valida: $PROXY_PORT"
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
  if [[ -z "$KIND" ]]; then
    KIND="$(site_kind "$FQDN")"
    if [[ $PHP_SET == yes ]]; then KIND=web; fi
  fi
  if [[ $PROXY_SET == no && $KIND == port ]]; then PROXY_PORT="$(site_meta_get "$FQDN" PROXY)"; fi
  [[ $PORT_SET == yes ]] || SITE_PORT="$(site_meta_get "$FQDN" PORT)"
  [[ $ROOT_SET == yes ]] || ROOT_SUB="$(site_meta_get "$FQDN" DOCROOT)"
  [[ -n "$HTACCESS" ]] || HTACCESS="$(site_meta_get "$FQDN" HTACCESS)"
  old_alias="$(site_meta_get "$FQDN" ALIASES_EXTRA)"
  if [[ $ALIAS_SET == no && -n "$old_alias" ]]; then read -r -a ALIASES <<<"$old_alias"; fi
fi
ALIASES_EXTRA="${ALIASES[*]}"
[[ "$HOST" == "www" ]] && ALIASES=("$DOMAIN" "${ALIASES[@]}")
for a in "${ALIASES[@]}"; do valid_domain "$a" || die "Alias non valido: $a"; done

# ---------- Porta -------------------------------------------------------------
[[ "$SITE_PORT" != 0 ]] || SITE_PORT=""
if [[ -n "$SITE_PORT" ]]; then
  [[ "$SITE_PORT" == "$PROXY_PORT" ]] && die "La porta $SITE_PORT non può essere insieme quella del sito e quella dell'app"
  port_check "$SITE_PORT"
  SITE_PROTO="$(port_proto "$SITE_PORT")"
  case "$SITE_PROTO:${SSL_MODE:-no}" in
    https:no) die "La porta $SITE_PORT è HTTPS: serve un certificato (Let's Encrypt o autofirmato). Per usare solo HTTP cambia prima la porta" ;;
    http:le|http:self) die "La porta $SITE_PORT è HTTP: scegli una porta HTTPS o togli HTTPS dal sito" ;;
    http:*) SSL_MODE=no ;;
  esac
fi

# ---------- Tipo del sito ----------------------------------------------------
KIND="${KIND:-web}"
[[ "$KIND" =~ ^(web|port|reverse|balancer|failover)$ ]] || die "Tipo di sito non valido: $KIND"
[[ $KIND == port || -z "$PROXY_PORT" ]] || die "--proxy vale solo per il tipo port"
SPEC="$(site_spec_file "$FQDN")"; CA_FILE="$(site_ca_file "$FQDN")"
if [[ $KIND == port ]]; then
  [[ -n "$PROXY_PORT" ]] || die "Indica la porta locale con --proxy"
  local_port_check "$PROXY_PORT"
fi
if kind_is_proxy "$KIND"; then
  [[ $PHP_SET == no ]] || die "Il tipo $KIND non si usa insieme a --php o --no-php"
  # Impostazioni salvate, poi quelle indicate ora
  spec_tmp="$(mktemp)"; trap 'rm -f "$spec_tmp"' EXIT
  if [[ -n "$SPEC_SRC" ]]; then
    if [[ "$SPEC_SRC" == - ]]; then head -c 65536 >"$spec_tmp"; else head -c 65536 -- "$SPEC_SRC" >"$spec_tmp"; fi
  elif [[ -f "$SPEC" ]]; then cat "$SPEC" >"$spec_tmp"; fi
  if [[ ${#O_SERVERS[@]} -gt 0 ]]; then
    sed -i '/^server\t/d' "$spec_tmp"
    for s in "${O_SERVERS[@]}"; do
      if [[ "$s" == *=* ]]; then printf 'server\t%s\t%s\n' "${s%=*}" "${s##*=}"; else printf 'server\t%s\t1\n' "$s"; fi
    done >>"$spec_tmp"
  fi
  if [[ ${#O_RULES[@]} -gt 0 || $O_NORULES == yes ]]; then sed -i '/^rule\t/d' "$spec_tmp"; fi
  for s in "${O_RULES[@]}"; do printf 'rule\t%s\n' "$s"; done >>"$spec_tmp"
  for s in "${O_LINES[@]}"; do printf '%s\n' "$s"; done >>"$spec_tmp"
  spec_load "$spec_tmp"
  [[ -z "$O_CHECK" ]] || P_CHECK="$O_CHECK"
  [[ -z "$O_EVERY" ]] || P_INTERVAL="$O_EVERY"
  spec_validate "$KIND"
elif [[ -n "$SPEC_SRC$O_CHECK$O_EVERY" || $((${#O_SERVERS[@]} + ${#O_RULES[@]} + ${#O_LINES[@]})) -gt 0 ]]; then
  die "Server e regole valgono solo per i tipi reverse, balancer e failover (--kind)"
fi

[[ $KIND == web ]] || USE_PHP=no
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

step "Sito $FQDN ($(kind_title "$KIND"))"

# Se la nuova configurazione ferma Apache, reload_apache rimette questi file
guard_site() {
  local v
  apache_guard "$VHOST" "/etc/apache2/sites-enabled/$FQDN.conf" "$CA_FILE"
  for v in $(php_installed_versions); do apache_guard "/etc/php/$v/fpm/pool.d/$FQDN.conf"; done
}
guard_site
# Certificati accettati dei server interni: prima di toccare il resto del sito
if kind_is_proxy "$KIND"; then
  install -d -m 755 "$SITES_META_DIR"
  if [[ $P_TLS == pin ]] && spec_has_https; then spec_pins "$FQDN" "$CA_FILE"; fi
fi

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

# Inoltro: righe per il protocollo indicato (http o https), vuote per un sito normale
if [[ $KIND != web ]]; then
  # shellcheck disable=SC2046
  a2enmod -q $(kind_modules "$KIND") >/dev/null
fi
site_proxy_block() {
  if [[ $KIND == port ]]; then proxy_block_port "$FQDN" "$PROXY_PORT" "$1"
  elif [[ $KIND != web ]]; then proxy_block "$FQDN" "$KIND" "$1"; fi
}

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
    if [[ -n "$SITE_PORT" ]]; then
      echo "    # Il sito usa la porta $SITE_PORT: qui restano la verifica Let's Encrypt e il rinvio"
      echo "    RewriteEngine On"
      echo "    RewriteCond %{REQUEST_URI} !^/\\.well-known/acme-challenge/"
      if [[ $SITE_PROTO == https && $CUR_MODE == no ]]; then echo "    RewriteRule ^ - [R=503,L]"   # in attesa del certificato
      else echo "    RewriteRule ^ $SITE_PROTO://%{SERVER_NAME}:$SITE_PORT%{REQUEST_URI} [R=302,L]"; fi
    elif [[ $CUR_MODE != no ]]; then
      echo "    RewriteEngine On"
      echo "    RewriteCond %{REQUEST_URI} !^/\\.well-known/acme-challenge/"
      echo "    RewriteRule ^ https://%{HTTP_HOST}%{REQUEST_URI} [R=301,L]"
    else
      [[ -n "$htaccess_block" ]] && echo "$htaccess_block"
      [[ -n "$php_block" ]] && echo "$php_block"
      site_proxy_block http
    fi
    echo "</VirtualHost>"
    if [[ $CUR_MODE != no || $SITE_PROTO == http ]]; then
      echo
      echo "<VirtualHost *:${SITE_PORT:-443}>"
      echo "    ServerName $FQDN"
      [[ -n "$alias_line" ]] && echo "$alias_line"
      echo "    DocumentRoot $DOCROOT"
      echo "    ErrorLog  $LOGDIR/error.log"
      echo "    CustomLog $LOGDIR/access.log combined"
      if [[ $CUR_MODE != no ]]; then
        echo "    Protocols h2 http/1.1"
        echo "    SSLEngine on"
      fi
      if [[ $CUR_MODE == le ]]; then
        echo "    SSLCertificateFile    $CERT_DIR/fullchain.pem"
        echo "    SSLCertificateKeyFile $CERT_DIR/privkey.pem"
        # HSTS vale per tutte le porte del nome: con una porta propria la porta 80 non sarebbe più raggiungibile
        echo "    Header always set Strict-Transport-Security \"max-age=$([[ -n "$SITE_PORT" ]] && echo 0 || echo 31536000)\""
      elif [[ $CUR_MODE == self ]]; then
        echo "    # Certificato autofirmato (add-site.sh --ssl-self)"
        echo "    SSLCertificateFile    $SELF_DIR/cert.pem"
        echo "    SSLCertificateKeyFile $SELF_DIR/key.pem"
      fi
      [[ -n "$htaccess_block" ]] && echo "$htaccess_block"
      [[ -n "$php_block" ]] && echo "$php_block"
      if [[ $CUR_MODE != no ]]; then site_proxy_block https; else site_proxy_block http; fi
      echo "</VirtualHost>"
    fi
  } >"$VHOST"
  # Il file contiene la chiave della pagina di stato: Apache lo legge come root
  if kind_is_proxy "$KIND"; then chmod 640 "$VHOST"; else chmod 644 "$VHOST"; fi
}

backup_file "$VHOST"
write_vhost
if [[ $META_ENABLED == yes ]]; then a2ensite -q "$FQDN" >/dev/null; else warn "Sito sospeso: configurazione aggiornata ma non attivata"; fi
PORT_ON="$SITE_PORT"; [[ $META_ENABLED == yes ]] || PORT_ON=""
ports_apply "$FQDN" "$PORT_ON"
reload_apache
ports_firewall "$FQDN" "$PORT_ON"
ok "Virtual host attivo"

if [[ $SSL_MODE == le && $CUR_MODE != le ]]; then
  request_certificate "$FQDN" "$FQDN" "${ALIASES[@]}"
  CUR_MODE=le
  guard_site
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
if kind_is_proxy "$KIND"; then
  spec_print >"$SPEC.tmp"; chmod 644 "$SPEC.tmp"; mv -f "$SPEC.tmp" "$SPEC"
  if [[ $P_TLS != pin ]]; then rm -f "$CA_FILE"; fi
else rm -f "$SPEC" "$CA_FILE"; fi
site_meta_write "$FQDN" \
  DOMAIN "$DOMAIN" HOST "$HOST" FQDN "$FQDN" \
  PHP "$([[ $USE_PHP == yes ]] && echo "$PHP_VER" || echo no)" \
  SSL "$(case $CUR_MODE in le) echo yes ;; self) echo self ;; *) echo no ;; esac)" \
  SSL_EXPIRES "$([[ $CUR_MODE == self ]] && date -d "$(self_cert_expiry "$FQDN")" +%F || true)" ALIASES_EXTRA "$ALIASES_EXTRA" ALIASES "${ALIASES[*]}" \
  DB "$META_DB" DOCROOT "$ROOT_SUB" PORT "$SITE_PORT" PROXY "$PROXY_PORT" KIND "$KIND" ENABLED "$META_ENABLED" USER "$SUSER" SITE_DIR "$SITE_DIR" \
  MODULES_PHP "$META_MOD_PHP" MODULES_APACHE "$META_MOD_APACHE" HTACCESS "$HTACCESS" \
  CREATED "$META_CREATED" UPDATED "$(date '+%F %T')"

# ---------- Record DNS (se le zone sono gestite dal server DNS di questo server)
if is_yes "${DNS_AUTO_RECORDS:-yes}" && [[ -f /etc/powerdns/pdns.d/gmysql.conf && -f "$BASE/dns-admin.sh" ]]; then
  bash "$BASE/dns-admin.sh" zone-sync-all --quiet || warn "Record DNS non aggiornati: usa dns-admin.sh zone-sync"
fi

# ---------- Riepilogo -------------------------------------------------------
proto=$([[ $CUR_MODE != no ]] && echo https || echo http)
cat <<SUM

  Tipo:       $(kind_title "$KIND")
  URL:        $proto://$FQDN${SITE_PORT:+:$SITE_PORT}/  ${ALIASES[*]:+(alias: ${ALIASES[*]})}
  Radice:     $DOCROOT
  Log:        $LOGDIR
  Utente:     $SUSER
  .htaccess:  $([[ "${HTACCESS:-$(htaccess_default)}" == yes ]] && echo "letti" || echo "ignorati")
  PHP:        $([[ $USE_PHP == yes ]] && echo "$PHP_VER" || echo "disattivato")
  HTTPS:      $(case $CUR_MODE in le) echo "Let's Encrypt" ;; self) echo "autofirmato ($SELF_DIR)" ;; *) echo "no" ;; esac)
$([[ -n "$PROXY_PORT" ]] && echo "  Inoltro:    http://127.0.0.1:$PROXY_PORT/")
$(if kind_is_proxy "$KIND"; then for i in "${!P_URLS[@]}"; do echo "  Server $((i + 1)):   ${P_URLS[$i]}"; done; fi)

SUM
