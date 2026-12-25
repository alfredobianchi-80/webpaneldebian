#!/usr/bin/env bash
# =============================================================================
# lib/web.sh - Funzioni per Apache, PHP-FPM e Let's Encrypt
# =============================================================================

WEB_ROOT="${WEB_ROOT:-/home/web}"
ACME_ROOT="/var/www/letsencrypt"

# Versione PHP inclusa nella release Debian
debian_native_php() {
  case "${DEBIAN_VERSION:-0}" in
    12) echo "8.2" ;;
    13) echo "8.4" ;;
    *)  echo "" ;;
  esac
}

valid_domain() { [[ "$1" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$ ]]; }
valid_host()   { [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; }

# Utente di sistema proprietario di un dominio: w_<dominio> (max 32 caratteri)
site_user() {
  local u="w_${1//[.-]/_}"
  echo "${u:0:32}"
}

# Nome sicuro per database/utente MySQL a partire da host.dominio
db_name_for() {
  local n="${1//[.-]/_}"
  echo "${n:0:64}"
}

php_fpm_service() { echo "php$1-fpm"; }

php_installed_versions() {
  local d
  for d in /etc/php/*/fpm; do [[ -d "$d" ]] && basename "$(dirname "$d")"; done
  return 0
}

reload_apache() {
  apache2ctl configtest 2>/dev/null || { apache2ctl configtest; die "Configurazione Apache non valida"; }
  systemctl reload-or-restart apache2
}

# ---------- .htaccess dei siti ------------------------------------------------
# Con "AllowOverride All" un sito può mandare le proprie richieste a un altro
# processo PHP-FPM (quello del pannello o di un altro sito). Perciò:
#  - i .htaccess attivati per un sito accettano solo le direttive qui sotto;
#    le altre (SetHandler, ProxyFCGISetEnvIf...) e quelle sconosciute (php_value)
#    vengono ignorate, senza errore 500;
#  - fcgi_guard toglie da ogni richiesta PHP_VALUE e PHP_ADMIN_VALUE: con quelle
#    variabili (anche da RewriteRule [E=...]) si potrebbe annullare open_basedir,
#    che impedisce al processo del pannello di eseguire i file di un sito.
HTACCESS_DIRECTIVES="RewriteEngine RewriteOptions RewriteBase RewriteCond RewriteRule Redirect RedirectMatch \
RedirectPermanent RedirectTemp ErrorDocument Header RequestHeader SetEnv UnsetEnv SetEnvIf SetEnvIfNoCase \
BrowserMatch BrowserMatchNoCase AddType AddCharset AddDefaultCharset AddEncoding AddLanguage DefaultLanguage \
AddOutputFilterByType FileETag AcceptPathInfo CGIPassAuth"

# htaccess_rules <rientro>: righe da mettere in un blocco <Directory>
htaccess_rules() {
  echo "$1AllowOverride AuthConfig Indexes Limit Options=Indexes,FollowSymLinks,SymLinksIfOwnerMatch,MultiViews Nonfatal=All"
  echo "$1AllowOverrideList $(xargs <<<"$HTACCESS_DIRECTIVES")"
}

fcgi_guard() {
  local f=/etc/apache2/conf-available/server-setup-fcgi.conf
  cat >"$f" <<'CONF'
# Generato da server-setup - non togliere: senza queste righe un .htaccess può
# annullare open_basedir e usare il processo PHP del pannello o di un altro sito.
# <Location> viene applicato dopo i .htaccess, quindi non si può aggirare da lì.
<Location "/">
    ProxyFCGISetEnvIf "true" "!PHP_VALUE"
    ProxyFCGISetEnvIf "true" "!PHP_ADMIN_VALUE"
</Location>
CONF
  a2enconf -q server-setup-fcgi >/dev/null
  # Installazioni con "AllowOverride All" per tutti i siti: stesse direttive ammesse
  local w=/etc/apache2/conf-available/web-root.conf
  if [[ -f "$w" ]] && grep -qE '^[[:space:]]*AllowOverride[[:space:]]+All[[:space:]]*$' "$w"; then
    { while IFS= read -r l; do
        if [[ "$l" =~ ^[[:space:]]*AllowOverride[[:space:]]+All[[:space:]]*$ ]]; then htaccess_rules "    "; else printf '%s\n' "$l"; fi
      done <"$w"; } >"$w.tmp"
    mv -f "$w.tmp" "$w"
  fi
}
# I siti senza una scelta propria leggono i .htaccess? (WEB_ALLOWOVERRIDE applicato da 02-web-stack.sh)
htaccess_default() {
  local v; v="$(awk '$1=="AllowOverride"{print $2; exit}' /etc/apache2/conf-available/web-root.conf 2>/dev/null || true)"
  if [[ -n "$v" && "${v,,}" != none ]]; then echo yes; else echo no; fi
}

# Moduli Apache attivi, senza il suffisso _module
apache_loaded() { { apache2ctl -M 2>/dev/null || true; } | sed -n 's/^ *\([a-z0-9_]*\)_module .*/\1/p' | xargs; }

ensure_certbot() {
  if ! command -v certbot &>/dev/null; then
    info "Installazione certbot (prima richiesta di certificato)"
    apt_install certbot
  fi
  mkdir -p /etc/letsencrypt/renewal-hooks/deploy
  cat >/etc/letsencrypt/renewal-hooks/deploy/reload-services.sh <<'HOOK'
#!/bin/sh
# Ricarica i servizi che usano i certificati dopo ogni rinnovo
for s in apache2 postfix dovecot; do
  systemctl is-active --quiet "$s" && systemctl reload "$s"
done
exit 0
HOOK
  chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-services.sh
}

# request_certificate <nome-cert> <dominio1> [dominio2...]
# Usa il metodo webroot con la directory ACME condivisa
request_certificate() {
  local name="$1"; shift
  [[ -n "${LE_EMAIL:-}" ]] || die "LE_EMAIL non impostata in config/server.conf"
  ensure_certbot
  local args=(certonly --cert-name "$name"
              --non-interactive --agree-tos -m "$LE_EMAIL" --keep-until-expiring --expand)
  if systemctl is-active --quiet apache2 && [[ -f /etc/apache2/conf-enabled/letsencrypt-acme.conf ]]; then
    args+=(--webroot -w "$ACME_ROOT")
  else
    # Senza Apache certbot usa un proprio server temporaneo sulla porta 80
    args+=(--standalone)
    command -v ufw &>/dev/null && ufw allow 80/tcp comment "HTTP (Let's Encrypt)" >/dev/null || true
  fi
  is_yes "${LE_STAGING:-no}" && args+=(--staging)
  local d; for d in "$@"; do args+=(-d "$d"); done
  info "Richiesta certificato Let's Encrypt per: $*"
  certbot "${args[@]}"
  ok "Certificato ottenuto: /etc/letsencrypt/live/$name/"
}

# ---------- Certificati autofirmati -----------------------------------------
# Per siti interni o di prova: i browser mostrano un avviso, ma il traffico è cifrato.
SELF_CERT_ROOT="${SELF_CERT_ROOT:-/etc/ssl/server-setup}"
self_cert_dir() { echo "$SELF_CERT_ROOT/$1"; }

# self_signed_cert <fqdn> <forza: yes|no> <nome1> [nome2...]
# Crea il certificato se manca, se i nomi sono cambiati, se scade entro 30 giorni
# o se richiesto. Ritorna 0 se ne ha creato uno nuovo, 1 se quello esistente va bene.
self_signed_cert() {
  local fqdn="$1" force="$2"; shift 2
  local dir; dir="$(self_cert_dir "$fqdn")"
  local days="${SELF_SIGNED_DAYS:-825}" san="" n want have
  for n in "$@"; do san+="${san:+,}DNS:$n"; done
  if [[ $force != yes && -f "$dir/cert.pem" && -f "$dir/key.pem" ]]; then
    want="$(printf '%s\n' "$@" | sort -u | xargs)"
    have="$(openssl x509 -in "$dir/cert.pem" -noout -ext subjectAltName 2>/dev/null \
            | grep -o 'DNS:[^,]*' | cut -d: -f2 | sort -u | xargs)"
    if [[ "$want" == "$have" ]] && openssl x509 -in "$dir/cert.pem" -noout -checkend $((30 * 86400)) >/dev/null; then
      return 1
    fi
  fi
  install -d -m 755 "$SELF_CERT_ROOT"; install -d -m 755 "$dir"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days "$days" \
    -subj "/CN=$fqdn" -addext "subjectAltName=$san" \
    -addext "basicConstraints=critical,CA:FALSE" -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=serverAuth" \
    -keyout "$dir/key.pem.new" -out "$dir/cert.pem.new" 2>/dev/null || die "Creazione del certificato non riuscita"
  chmod 600 "$dir/key.pem.new"; chmod 644 "$dir/cert.pem.new"
  mv -f "$dir/key.pem.new" "$dir/key.pem"; mv -f "$dir/cert.pem.new" "$dir/cert.pem"
  return 0
}
self_cert_expiry() { openssl x509 -in "$(self_cert_dir "$1")/cert.pem" -noout -enddate 2>/dev/null | cut -d= -f2; }

# ---------- Dati dei siti ---------------------------------------------------
# Un file per sito in /etc/server-setup/sites/<fqdn>.conf (formato KEY="valore"),
# letto da add-site.sh, site-ctl.sh e dal pannello web.
SITES_META_DIR="${SITES_META_DIR:-/etc/server-setup/sites}"

site_meta_file() { echo "$SITES_META_DIR/$1.conf"; }

# site_meta_write <fqdn> CHIAVE valore [CHIAVE valore ...]
site_meta_write() {
  local f; f="$(site_meta_file "$1")"; shift
  install -d -m 755 "$SITES_META_DIR"
  {
    echo "# Generato da add-site.sh - non modificare a mano"
    while [[ $# -ge 2 ]]; do
      printf '%s="%s"\n' "$1" "${2//\"/}"
      shift 2
    done
  } >"$f.tmp"
  chmod 644 "$f.tmp"; mv "$f.tmp" "$f"
}

# site_meta_get <fqdn> CHIAVE   (stampa il valore, vuoto se assente)
site_meta_get() {
  local f; f="$(site_meta_file "$1")"
  [[ -f "$f" ]] || return 0
  sed -n "s/^$2=\"\(.*\)\"$/\1/p" "$f" | head -n1
}

# site_meta_set <fqdn> CHIAVE valore   (modifica una sola chiave)
site_meta_set() {
  local f; f="$(site_meta_file "$1")"
  [[ -f "$f" ]] || return 0
  if grep -q "^$2=" "$f"; then sed -i "s|^$2=.*|$2=\"$3\"|" "$f"; else echo "$2=\"$3\"" >>"$f"; fi
}
