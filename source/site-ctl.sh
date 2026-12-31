#!/usr/bin/env bash
# =============================================================================
# site-ctl.sh - Sospende, riattiva o elimina un sito creato con add-site.sh
# =============================================================================
# Uso: sudo ./site-ctl.sh <dominio> <host> <azione> [opzioni]
#
# Azioni:
#   enable           riattiva il sito
#   disable          sospende il sito (Apache non lo serve più, i file restano)
#   delete           elimina vhost, pool PHP e certificato
#   info             mostra i dati del sito
#   modules          imposta i moduli PHP e Apache richiesti dal sito:
#                      --php "intl gd mysqli"   (vuoto = nessuno)
#                      --apache "rewrite headers"
#                    senza opzioni mostra l'elenco salvato
#   modules-check    verifica i moduli e indica quelli mancanti: quelli richiesti con
#                    "modules" (anche come nome di pacchetto, es. php-mysql) e i moduli
#                    Apache necessari alla configurazione del sito e ai suoi .htaccess
#                    (con --tsv: tipo, modulo, stato, suggerimento, rimedio:
#                    pkg:<pacchetto>, phpenmod:<versione>:<modulo>, a2enmod:<modulo> o -,
#                    motivi: richiesto, php, https, inoltro, htaccess)
#   servers          server collegati di un proxy, con il loro stato secondo Apache
#                      --test    prova ora ognuno con una richiesta
#                      --tsv     indirizzo, peso, stato (ok, down, unknown), esito della prova
#   db-credentials   mostra il file con le credenziali del database principale del sito
#                    (<cartella del sito>/db-credentials.txt, scritto da add-site.sh --db)
#   cert-export      copia in uno zip il certificato HTTPS usato dal sito (Let's Encrypt
#                    o autofirmato): certificato, catena e informazioni
#                      --key      aggiunge la chiave privata
#                      --base64   scrive lo zip in base64 sull'output (per il pannello);
#                                 senza, lo salva nella cartella corrente
#
# Opzioni di delete:
#   --delete-files   elimina anche /home/web/<dominio>/<host> (file e log)
#   --drop-db        elimina anche i database del sito (e gli utenti con lo stesso nome)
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
[[ $# -ge 3 ]] || usage 1
DOMAIN="${1,,}"; HOST="${2,,}"; ACTION="$3"; shift 3
DELETE_FILES=no; DROP_DB=no; TSV=no; WITH_KEY=no; B64=no; ONLY_APACHE=no; TEST=no
MOD_PHP=""; MOD_PHP_SET=no; MOD_APACHE=""; MOD_APACHE_SET=no
while [[ $# -gt 0 ]]; do
  case "$1" in
    --delete-files) DELETE_FILES=yes ;;
    --drop-db)      DROP_DB=yes ;;
    --php)          MOD_PHP="${2-}"; MOD_PHP_SET=yes; shift ;;
    --apache)       MOD_APACHE="${2-}"; MOD_APACHE_SET=yes; shift ;;
    --tsv)          TSV=yes ;;
    --only-apache)  ONLY_APACHE=yes ;;
    --test)         TEST=yes ;;
    --key)          WITH_KEY=yes ;;
    --base64)       B64=yes ;;
    *) die "Opzione sconosciuta: $1" ;;
  esac
  shift
done

valid_domain "$DOMAIN" || die "Dominio non valido: $DOMAIN"
valid_host "$HOST"     || die "Host non valido: $HOST"
FQDN="$HOST.$DOMAIN"
META="$(site_meta_file "$FQDN")"
VHOST="/etc/apache2/sites-available/$FQDN.conf"
[[ -f "$META" || -f "$VHOST" ]] || die "Sito $FQDN non trovato"
SITE_DIR="$WEB_ROOT/$DOMAIN/$HOST"

# Elenco di moduli: nomi separati da spazi o virgole, al massimo 60
mod_list() {
  local -a l; local m
  read -r -a l <<<"${1//,/ }"
  [[ ${#l[@]} -le 60 ]] || die "Troppi moduli (massimo 60)"
  for m in "${l[@]}"; do
    [[ "$m" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,40}$ ]] || die "Nome di modulo non valido: $m"
  done
  printf '%s\n' "${l[@]}" | awk '!seen[tolower($0)]++' | xargs
}
# Nome PHP normalizzato: minuscolo, "-" -> "_", senza prefisso php-
# (tolto anche il prefisso con la versione: php8.4-mysql -> mysql)
mod_php_name() { local n="${1,,}"; [[ "$n" =~ ^php([0-9]\.[0-9]+)?-(.+)$ ]] && n="${BASH_REMATCH[2]}"; echo "${n//-/_}"; }
# Pacchetto Debian che contiene l'estensione (phpX.Y-<nome>)
mod_php_pkg() {
  case "$1" in
    mysqli|pdo_mysql|mysqlnd) echo mysql ;;
    pdo_pgsql)                echo pgsql ;;
    pdo_sqlite)               echo sqlite3 ;;
    simplexml|dom|xmlreader|xmlwriter|xsl) echo xml ;;
    *) echo "${1//_/-}" ;;
  esac
}
# Estensioni attivate da un pacchetto phpX.Y-<nome> installato, dai suoi file .ini:
# il pacchetto "mysql" contiene mysqli, mysqlnd e pdo_mysql, nessuna si chiama "mysql".
# Ritorna 1 se il pacchetto non è installato.
mod_php_pkg_exts() {
  local f
  [[ "$(dpkg-query -W -f '${db:Status-Status}' "$1" 2>/dev/null)" == installed ]] || return 1
  while IFS= read -r f; do
    if [[ "$f" =~ (/mods-available/|^/usr/share/php[^/]*/[^/]+/)([a-z0-9_]+)\.ini$ ]]; then echo "${BASH_REMATCH[2]}"; fi
  done < <(dpkg -L "$1")
}
# Nome Apache normalizzato: senza mod_ e _module
mod_apache_name() { local n="${1,,}"; n="${n#mod_}"; echo "${n%_module}"; }
# Moduli Apache usati dalle direttive del .htaccess nella radice del sito.
# Il file è del sito: niente collegamenti simbolici, solo i primi 256 KB.
htaccess_modules() {
  local f="$1/.htaccess"
  [[ -f "$f" && ! -L "$f" ]] || return 0
  timeout 5 head -c 262144 -- "$f" | awk '
    BEGIN { split("rewriteengine rewrite rewriterule rewrite header headers requestheader headers expiresactive expires expiresbytype expires expiresdefault expires setenvif setenvif setenvifnocase setenvif browsermatch setenvif browsermatchnocase setenvif setenv env addoutputfilterbytype filter authuserfile authn_file authgroupfile authz_groupfile redirect alias redirectmatch alias", a, " ")
            for (i = 1; i in a; i += 2) m[a[i]] = a[i+1] }
    { d = tolower($1); if (d in m) print m[d]
      if (d == "addoutputfilterbytype" && toupper($2) ~ /DEFLATE/) print "deflate"
      if (d == "authtype" && tolower($2) ~ /^"?basic/) print "auth_basic" }' | sort -u
}

case "$ACTION" in
  enable)
    [[ -f "$VHOST" ]] || die "Virtual host di $FQDN mancante: rilancia add-site.sh"
    port="$(site_meta_get "$FQDN" PORT)"
    [[ -z "$port" ]] || port_check "$port"
    apache_guard "/etc/apache2/sites-enabled/$FQDN.conf"
    a2ensite -q "$FQDN" >/dev/null
    ports_apply "$FQDN" "$port"
    reload_apache
    ports_firewall "$FQDN" "$port"
    site_meta_set "$FQDN" ENABLED yes
    ok "Sito $FQDN riattivato" ;;

  disable)
    a2dissite -q "$FQDN" >/dev/null 2>&1 || true
    ports_apply "$FQDN" ""
    reload_apache
    ports_firewall "$FQDN" ""
    site_meta_set "$FQDN" ENABLED no
    ok "Sito $FQDN sospeso (i file restano in $SITE_DIR)" ;;

  info)
    if [[ -f "$META" ]]; then grep -v '^#' "$META"; else cat "$VHOST"; fi ;;

  modules)
    [[ -f "$META" ]] || die "Dati del sito $FQDN mancanti: rilancia add-site.sh"
    if [[ $MOD_PHP_SET == no && $MOD_APACHE_SET == no ]]; then
      echo "PHP:    $(site_meta_get "$FQDN" MODULES_PHP)"
      echo "Apache: $(site_meta_get "$FQDN" MODULES_APACHE)"
      exit 0
    fi
    if [[ $MOD_PHP_SET == yes ]]; then
      MOD_PHP="$(mod_list "$MOD_PHP")" || exit 1
      site_meta_set "$FQDN" MODULES_PHP "$MOD_PHP"
    fi
    if [[ $MOD_APACHE_SET == yes ]]; then
      MOD_APACHE="$(mod_list "$MOD_APACHE")" || exit 1
      site_meta_set "$FQDN" MODULES_APACHE "$MOD_APACHE"
    fi
    ok "Moduli richiesti da $FQDN salvati" ;;

  modules-check)
    [[ -f "$META" ]] || die "Dati del sito $FQDN mancanti: rilancia add-site.sh"
    want_php="$(site_meta_get "$FQDN" MODULES_PHP)"; want_apache="$(site_meta_get "$FQDN" MODULES_APACHE)"
    php_ver="$(site_meta_get "$FQDN" PHP)"
    missing=0; total=0
    out() {  # out <tipo> <modulo> <ok|missing|disabled|nophp> <suggerimento> [rimedio] [motivi]
      total=$((total + 1))
      [[ $3 == ok ]] || missing=$((missing + 1))
      if [[ $TSV == yes ]]; then printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:--}" "${5:--}" "${6:-richiesto}"
      else
        case "$3" in
          ok)       ok "$1 $2" ;;
          nophp)    warn "$1 $2: il sito non usa PHP" ;;
          disabled) warn "$1 $2: presente ma non attivo${4:+ - $4}" ;;
          *)        warn "$1 $2: mancante${4:+ - $4}" ;;
        esac
      fi
    }
    if [[ -n "$want_php" && $ONLY_APACHE == no ]]; then
      loaded=""
      if [[ -n "$php_ver" && "$php_ver" != no ]]; then
        bin="$(command -v "php-fpm$php_ver" || command -v "php$php_ver" || true)"
        [[ -n "$bin" ]] && loaded=" $({ "$bin" -m 2>/dev/null || true; } | grep -v '^\[' | tr 'A-Z ' 'a-z_' | xargs) "
        # Cartella delle estensioni: un .ini rimasto dopo la rimozione del pacchetto non basta
        extdir=""
        [[ -z "$bin" ]] || extdir="$({ "$bin" -i 2>/dev/null || true; } | sed -n 's/^extension_dir => \([^ ]*\) .*/\1/p' | head -n1)"
        # "Zend OPcache" compare come zend_opcache
        [[ "$loaded" == *" zend_opcache "* ]] && loaded+="opcache "
      fi
      for m in $want_php; do
        n="$(mod_php_name "$m")"
        if [[ -z "$php_ver" || "$php_ver" == no ]]; then out PHP "$m" nophp ""; continue; fi
        if [[ "$loaded" == *" $n "* ]]; then out PHP "$m" ok ""; continue; fi
        if [[ -f "/etc/php/$php_ver/mods-available/$n.ini" && ( -z "$extdir" || -f "$extdir/$n.so" ) ]]; then
          out PHP "$m" disabled "attivalo con: phpenmod -v $php_ver $n && systemctl reload php$php_ver-fpm" "phpenmod:$php_ver:$n"; continue
        fi
        # Nome di un pacchetto (php-mysql, php8.4-xml...): valgono le estensioni che contiene
        pkg="php$php_ver-${n//_/-}"
        if exts="$(mod_php_pkg_exts "$pkg")"; then
          off=""
          for e in $exts; do [[ "$loaded" == *" $e "* ]] || { off="$e"; break; }; done
          if [[ -z "$off" ]]; then out PHP "$m" ok ""
          else out PHP "$m" disabled "attivalo con: phpenmod -v $php_ver $off && systemctl reload php$php_ver-fpm" "phpenmod:$php_ver:$off"; fi
          continue
        fi
        pkg="php$php_ver-$(mod_php_pkg "$n")"
        if apt-cache show "$pkg" &>/dev/null; then out PHP "$m" missing "installalo con: apt install $pkg" "pkg:$pkg"
        else out PHP "$m" missing "nessun pacchetto $pkg: verifica il nome"; fi
      done
    fi
    # Moduli Apache: richiesti dall'utente, dalla configurazione del sito e dal .htaccess
    declare -A why=(); order=()
    need() {  # need <motivo> <modulo>...
      local r="$1" x k; shift
      for x in "$@"; do
        k="$(mod_apache_name "$x")"
        if [[ -z "${why[$k]:-}" ]]; then order+=("$k"); why[$k]="$r"
        elif [[ ",${why[$k]}," != *",$r,"* ]]; then why[$k]+=",$r"; fi
      done
    }
    # shellcheck disable=SC2086
    [[ -z "$want_apache" ]] || need richiesto $want_apache
    kind="$(site_kind "$FQDN")"
    [[ -z "$php_ver" || "$php_ver" == no ]] || need php proxy proxy_fcgi dir
    case "$(site_meta_get "$FQDN" SSL)" in yes) need https ssl rewrite http2 headers ;; self) need https ssl rewrite http2 ;; esac
    # shellcheck disable=SC2046
    [[ "$kind" == web ]] || need inoltro $(kind_modules "$kind")
    hta="$(site_meta_get "$FQDN" HTACCESS)"
    if [[ "$kind" == web && "${hta:-$(htaccess_default)}" == yes ]]; then
      sub="$(site_meta_get "$FQDN" DOCROOT)"
      while IFS= read -r x; do [[ -z "$x" ]] || need htaccess "$x"; done < <(
        { htaccess_modules "$SITE_DIR/httpdocs"; [[ -z "$sub" ]] || htaccess_modules "$SITE_DIR/httpdocs/$sub"; } | sort -u)
    fi
    if [[ ${#order[@]} -gt 0 ]]; then
      # APACHE_LOADED: elenco già letto da chi verifica molti siti (sys-admin.sh)
      loaded=" ${APACHE_LOADED:-$(apache_loaded)} "
      for n in "${order[@]}"; do
        if [[ "$loaded" == *" $n "* ]]; then out Apache "$n" ok "" - "${why[$n]}"
        elif [[ -f "/etc/apache2/mods-available/$n.load" ]]; then
          out Apache "$n" disabled "attivalo con: a2enmod $n && systemctl reload apache2" "a2enmod:$n" "${why[$n]}"
        elif apt-cache show "libapache2-mod-${n//_/-}" &>/dev/null; then
          out Apache "$n" missing "installalo con: apt install libapache2-mod-${n//_/-}" "pkg:libapache2-mod-${n//_/-}" "${why[$n]}"
        else out Apache "$n" missing "modulo non installato" - "${why[$n]}"; fi
      done
    fi
    if [[ $TSV == no ]]; then
      if [[ $total -eq 0 ]]; then info "Nessun modulo necessario: aggiungine con l'azione modules"
      elif [[ $missing -eq 0 ]]; then ok "Tutti i moduli necessari sono presenti"
      else warn "Moduli mancanti: $missing"; fi
    fi ;;

  delete)
    ask_yes_no "Eliminare il sito $FQDN?" n || exit 0
    a2dissite -q "$FQDN" >/dev/null 2>&1 || true
    rm -f "$VHOST"
    for v in $(php_installed_versions); do
      if [[ -f "/etc/php/$v/fpm/pool.d/$FQDN.conf" ]]; then
        rm -f "/etc/php/$v/fpm/pool.d/$FQDN.conf"
        systemctl reload "php$v-fpm"
      fi
    done
    ports_apply "$FQDN" ""
    reload_apache
    ports_firewall "$FQDN" ""
    ok "Virtual host e pool PHP eliminati"

    if command -v certbot &>/dev/null && [[ -d "/etc/letsencrypt/live/$FQDN" ]]; then
      certbot delete --non-interactive --cert-name "$FQDN" >/dev/null && ok "Certificato eliminato"
    fi
    if [[ -d "$(self_cert_dir "$FQDN")" ]]; then
      rm -rf "$(self_cert_dir "$FQDN")" && ok "Certificato autofirmato eliminato"
    fi

    dbs="$(site_meta_get "$FQDN" DB)"
    for db in $dbs; do
      if [[ $DROP_DB == yes ]]; then
        mariadb -e "DROP DATABASE IF EXISTS \`$db\`;"
        # Utente con lo stesso nome del database (creato da add-site.sh o dal pannello)
        u="${db:0:32}"
        if [[ -n "$(mariadb -N -e "SELECT 1 FROM mysql.user WHERE User='$u' AND Host='localhost'")" ]]; then
          ASSUME_YES=yes bash "$BASE/db-admin.sh" user-del "$u" >/dev/null || warn "Utente $u non eliminato"
        fi
        ok "Database $db eliminato"
      else
        info "Database $db conservato"
      fi
    done

    # Account FTP del sito e percorsi degli account liberi dentro il sito
    # (prima dei file: le loro cartelle vanno smontate)
    if [[ -f /etc/pure-ftpd/db/mysql.conf ]]; then
      bash "$BASE/ftp-admin.sh" site-del "$FQDN" || warn "Account FTP del sito non eliminati"
    fi

    # Pianificazioni del sito, prima dei file e dell'utente: ferma anche quelle in corso
    if [[ -f /var/lib/server-schedule/schedule.sqlite ]]; then
      bash "$BASE/schedule-admin.sh" site-del "$FQDN" || warn "Pianificazioni del sito non eliminate"
    fi

    if [[ $DELETE_FILES == yes ]]; then
      rm -rf "${SITE_DIR:?}"
      ok "File eliminati: $SITE_DIR"
      # Ultimo sito del dominio: rimuove anche la cartella e l'utente del dominio
      if [[ -d "$WEB_ROOT/$DOMAIN" && -z "$(ls -A "$WEB_ROOT/$DOMAIN")" ]]; then
        rmdir "$WEB_ROOT/$DOMAIN"
        u="$(site_user "$DOMAIN")"
        id "$u" &>/dev/null && userdel "$u" && ok "Utente $u eliminato"
      fi
    else
      info "File conservati in $SITE_DIR"
    fi
    rm -f "$META" "$(site_spec_file "$FQDN")" "$(site_ca_file "$FQDN")"
    ok "Sito $FQDN eliminato" ;;

  servers)
    kind="$(site_kind "$FQDN")"
    kind_is_proxy "$kind" || die "Il sito $FQDN non ha server collegati ($(kind_title "$kind"))"
    spec_load "$(site_spec_file "$FQDN")"
    states=()
    if [[ "$(site_meta_get "$FQDN" ENABLED)" == yes ]]; then mapfile -t states < <(proxy_states "$FQDN"); fi
    if [[ $TEST == yes ]]; then
      # tutti insieme: un server spento fa aspettare qualche secondo
      tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
      for i in "${!P_URLS[@]}"; do proxy_probe "$FQDN" "${P_URLS[$i]}" >"$tmp/$i" & done
      wait
    fi
    for i in "${!P_URLS[@]}"; do
      st="${states[$i]:-unknown}"; pr="-"; why="-"
      if [[ $TEST == yes ]]; then IFS=$'\t' read -r pr why <"$tmp/$i" || true; fi
      if [[ $TSV == yes ]]; then printf '%s\t%s\t%s\t%s\t%s\n' "${P_URLS[$i]}" "${P_WEIGHTS[$i]}" "$st" "$pr" "$why"
      else
        case "$st" in ok) l="funziona" ;; down) l="non raggiungibile" ;; *) l="stato sconosciuto" ;; esac
        echo "$((i + 1)). ${P_URLS[$i]}  $l$([[ $TEST == no ]] || echo "  -  prova: $why")"
      fi
    done ;;

  db-credentials)
    cred="$SITE_DIR/db-credentials.txt"
    [[ -f "$cred" && ! -L "$cred" ]] || die "Il sito $FQDN non ha il file delle credenziali del database ($cred)"
    cat "$cred" ;;

  cert-export)
    # Il certificato è quello indicato nel vhost HTTPS (Let's Encrypt o autofirmato)
    cert="$(awk '$1=="SSLCertificateFile"{print $2; exit}' "$VHOST" 2>/dev/null)"
    key="$(awk '$1=="SSLCertificateKeyFile"{print $2; exit}' "$VHOST" 2>/dev/null)"
    [[ -n "$cert" && -f "$cert" ]] || die "Il sito $FQDN non usa HTTPS: nessun certificato da scaricare"
    command -v zip &>/dev/null || die "Manca il programma zip: installalo con 'apt install zip'"
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    pre="$tmp/$FQDN"
    if [[ "$cert" == */fullchain.pem ]]; then        # Let's Encrypt
      type="Let's Encrypt"; d="$(dirname "$cert")"
      cp "$d/cert.pem" "$pre-cert.pem"; cp "$d/chain.pem" "$pre-chain.pem"; cp "$d/fullchain.pem" "$pre-fullchain.pem"
    else                                              # autofirmato: il certificato è anche la catena completa
      type="autofirmato"
      cp "$cert" "$pre-cert.pem"; cp "$cert" "$pre-fullchain.pem"
    fi
    if [[ $WITH_KEY == yes ]]; then
      [[ -n "$key" && -f "$key" ]] || die "Chiave privata non trovata"
      cp "$key" "$pre-privkey.pem"; chmod 600 "$pre-privkey.pem"
    fi
    {
      echo "Certificato HTTPS di $FQDN ($type)"
      echo "Esportato il $(date '+%d/%m/%Y %H:%M') da $(hostname -f 2>/dev/null || hostname)"
      echo
      openssl x509 -in "$pre-cert.pem" -noout -subject -issuer -startdate -enddate -ext subjectAltName 2>/dev/null \
        | sed 's/^notBefore=/Valido dal: /; s/^notAfter=/Valido fino al: /; s/^subject=/Soggetto: /; s/^issuer=/Emesso da: /'
      echo
      echo "File:"
      echo "  $FQDN-cert.pem       certificato del sito"
      if [[ -f "$pre-chain.pem" ]]; then echo "  $FQDN-chain.pem      certificati intermedi"; fi
      echo "  $FQDN-fullchain.pem  certificato con gli intermedi (quello usato dal server web)"
      if [[ -f "$pre-privkey.pem" ]]; then echo "  $FQDN-privkey.pem    CHIAVE PRIVATA: conservala in modo sicuro"; fi
    } | sed 's/$/\r/' >"$tmp/LEGGIMI.txt"
    (cd "$tmp" && zip -q -X certificati.zip LEGGIMI.txt "$FQDN"-*.pem)
    if [[ $B64 == yes ]]; then
      base64 -w0 "$tmp/certificati.zip"; echo
    else
      out="$PWD/$FQDN-certificati-$(date +%F).zip"
      install -m 600 "$tmp/certificati.zip" "$out"
      ok "Certificati salvati in $out"
    fi ;;

  *) usage 1 ;;
esac
