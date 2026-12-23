#!/usr/bin/env bash
# =============================================================================
# db-admin.sh - Gestione di database e utenti MariaDB (anche non legati a siti)
# =============================================================================
# Uso: sudo ./db-admin.sh <comando> [argomenti]
#
#   db-list     [--tsv]              database con dimensione e sito collegato
#   sysdb-list  [--tsv]              database di sistema (protetti): byte, tabelle, uso
#   db-add      <database>           crea un database indipendente (utf8mb4)
#   db-add      <nome> --site <host.dominio>
#                                    crea un database del sito, chiamato
#                                    <prefisso del sito>_<nome> (es. www_esempio_it_shop)
#   db-del      <database>           elimina un database e tutti i suoi dati
#   user-list   [database] [--tsv]   utenti, database e indirizzi da cui si collegano
#   user-add    <utente> <database>  crea un utente con tutti i permessi sul database
#                                    (password chiesta o letta da stdin)
#   user-passwd <utente>             cambia password
#   user-del    <utente>             elimina l'utente
#   grant       <utente> <database>  dà a un utente esistente l'accesso a un altro database
#   revoke      <utente> <database>  toglie l'accesso
#   grants-fix                       ripara gli accessi dalla rete creati con le versioni
#                                    0.11.2-0.14.0 (lo lancia install-panel.sh)
#
# Accesso dall'esterno (con DB_REMOTE="yes" in server.conf):
#   remote-setup                     applica DB_REMOTE: ascolto in rete, TLS, firewall
#   host-add    <utente> <rete>      permette all'utente di collegarsi da un IP o una
#                                    rete IPv4 (es. 203.0.113.10, 192.168.1.0/24)
#   host-del    <utente> <rete>
#
# Nomi ammessi: lettere minuscole, numeri e _ (database max 64, utenti max 32).
# I database di sistema, della posta, dell'FTP e del DNS sono protetti.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
require_root
load_config

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }
# -r: senza, il client raddoppia le barre rovesciate (asset\_x diventa asset\\_x)
sql() { mariadb -N -B -r -e "$1"; }
# In mysql.db il nome è un modello con il _ protetto (asset\_x): questa espressione lo
# riporta al nome vero. CHAR(92) è la barra rovesciata.
DB_NAME_SQL="REPLACE(d.Db, CHAR(92), '')"
need() { [[ -n "${1:-}" ]] || usage 1; }

PROTECTED_DB=" mysql information_schema performance_schema sys ${MAIL_DB_NAME:-mailserver} ${FTP_DB_NAME:-ftpserver} ${DNS_DB_NAME:-powerdns} "
PROTECTED_USER=" root mysql mariadb.sys ${DB_ADMIN_USER:-dbadmin} ${MAIL_DB_USER:-mailuser} ${FTP_DB_USER:-ftpuser} ${DNS_DB_USER:-pdns} "
REMOTE_CNF=/etc/mysql/mariadb.conf.d/90-server-setup-remote.cnf
SSL_DIR=/etc/mysql/ssl
FW_COMMENT="MariaDB remoto"

valid_db()   { [[ "$1" =~ ^[a-z0-9_]{1,64}$ ]] || die "Nome database non valido: $1"; }
valid_user() { [[ "$1" =~ ^[a-z0-9_]{1,32}$ ]] || die "Nome utente non valido: $1"; }
not_protected_db()   { [[ "$PROTECTED_DB" != *" $1 "* ]] || die "Il database $1 è protetto"; }
not_protected_user() { [[ "$PROTECTED_USER" != *" $1 "* ]] || die "L'utente $1 è protetto"; }
db_exists()   { [[ -n "$(sql "SELECT SCHEMA_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$1'")" ]]; }
user_exists() { [[ -n "$(sql "SELECT User FROM mysql.user WHERE User='$1' AND Host='localhost'")" ]]; }
remote_on()   { [[ -f "$REMOTE_CNF" ]]; }
# Tutti gli host dell'utente (localhost e quelli remoti)
user_hosts()  { sql "SELECT Host FROM mysql.user WHERE User='$1' ORDER BY Host='localhost' DESC, Host"; }
remote_hosts() { sql "SELECT Host FROM mysql.user WHERE User='$1' AND Host<>'localhost' ORDER BY Host"; }

read_password() {
  local p1 p2
  if [[ -t 0 ]]; then
    read -r -s -p "Password (vuota = generata): " p1; echo >&2
    if [[ -n "$p1" ]]; then
      read -r -s -p "Ripeti password: " p2; echo >&2
      [[ "$p1" == "$p2" ]] || die "Le password non coincidono"
    fi
  else
    read -r p1 || true   # password da stdin (usato dal pannello)
  fi
  if [[ -z "$p1" ]]; then
    p1="$(random_password 20)"; echo "Password generata: $p1" >&2
  fi
  [[ ${#p1} -ge 10 ]] || die "Password troppo corta (minimo 10 caratteri)"
  [[ "$p1" != *"'"* && "$p1" != *"\\"* ]] || die "La password non può contenere apici o barre rovesciate"
  echo "$p1"
}

# ----- database dei siti: chiave DB nei dati del sito, elenco separato da spazi
db_site() {
  local f
  for f in "$SITES_META_DIR"/*.conf; do
    [[ -f "$f" ]] && grep -qE "^DB=\"(.* )?$1( .*)?\"$" "$f" && { basename "$f" .conf; return; }
  done
  return 0
}
site_db_add() {   # site_db_add <fqdn> <db>
  local cur; cur="$(site_meta_get "$1" DB)"
  [[ " $cur " == *" $2 "* ]] || site_meta_set "$1" DB "$(echo "$cur $2" | xargs)"
}
site_db_del() {
  local cur new="" d; cur="$(site_meta_get "$1" DB)"
  for d in $cur; do [[ "$d" == "$2" ]] || new+=" $d"; done
  site_meta_set "$1" DB "$(echo "$new" | xargs)"
}

# ----- reti: 192.168.1.0/24 <-> host MariaDB 192.168.1.0/255.255.255.0 --------
ip2int() { local a b c d; IFS=. read -r a b c d <<<"$1"; echo $(( (a << 24) | (b << 16) | (c << 8) | d )); }
int2ip() { echo "$(( ($1 >> 24) & 255 )).$(( ($1 >> 16) & 255 )).$(( ($1 >> 8) & 255 )).$(( $1 & 255 ))"; }
valid_ipv4() {
  local o; [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  for o in ${1//./ }; do (( 10#$o <= 255 )) || return 1; done
}
# Converte IP o rete nel formato host di MariaDB
net_to_host() {
  local n="$1" ip bits mask
  if [[ "$n" == "0.0.0.0/0" || "$n" == "any" ]]; then echo "%"; return; fi
  if [[ "$n" == */* ]]; then
    ip="${n%/*}"; bits="${n#*/}"
    valid_ipv4 "$ip" && [[ "$bits" =~ ^[0-9]{1,2}$ ]] && (( bits >= 8 && bits <= 32 )) \
      || die "Rete non valida: $n (es. 192.168.1.0/24, da /8 a /32)"
    (( bits == 32 )) && { echo "$ip"; return; }
    mask=$(( (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
    echo "$(int2ip $(( $(ip2int "$ip") & mask )))/$(int2ip "$mask")"
  elif valid_ipv4 "$n"; then
    echo "$n"
  elif [[ "$n" =~ ^[0-9a-fA-F:]+$ && "$n" == *:*:* ]]; then
    echo "${n,,}"
  else
    die "Indirizzo non valido: $n (IP singolo IPv4/IPv6 o rete IPv4 come 192.168.1.0/24)"
  fi
}
host_to_net() {   # inverso, per mostrare le reti come 192.168.1.0/24
  local h="$1" ip mask m bits=0
  if [[ "$h" == "%" ]]; then echo "0.0.0.0/0"; return; fi
  if [[ "$h" == */* ]]; then
    ip="${h%/*}"; mask="${h#*/}"; m="$(ip2int "$mask")"
    while (( m & 0x80000000 )); do bits=$((bits + 1)); m=$(( (m << 1) & 0xFFFFFFFF )); done
    echo "$ip/$bits"
  else
    echo "$h"
  fi
}

# Regole ufw per la porta 3306: solo dalle reti degli utenti remoti
fw_sync() {
  command -v ufw >/dev/null && [[ "$(ufw status)" == *"Status: active"* ]] || return 0
  local want=() have=() h u src line
  if remote_on; then
    while IFS=$'\t' read -r u h; do
      [[ -n "$u" && "$PROTECTED_USER" != *" $u "* ]] || continue
      src="$(host_to_net "$h")"; [[ "$src" == "0.0.0.0/0" ]] && src="any"
      [[ " ${want[*]} " == *" $src "* ]] || want+=("$src")
    done < <(sql "SELECT User, Host FROM mysql.user WHERE Host<>'localhost' AND Host NOT IN ('127.0.0.1','::1')")
  fi
  while IFS= read -r line; do
    [[ "$line" == *"# $FW_COMMENT"* && "$line" != *"(v6)"* ]] || continue
    src="$(awk '{print $3}' <<<"$line")"; [[ "$src" == Anywhere ]] && src=any
    have+=("$src")
  done < <(ufw status)
  for src in "${have[@]}"; do
    [[ " ${want[*]} " == *" $src "* ]] && continue
    if [[ $src == any ]]; then ufw delete allow 3306/tcp >/dev/null 2>&1 || true
    else ufw delete allow from "$src" to any port 3306 proto tcp >/dev/null 2>&1 || true; fi
  done
  for src in "${want[@]}"; do
    [[ " ${have[*]} " == *" $src "* ]] && continue
    if [[ $src == any ]]; then ufw allow 3306/tcp comment "$FW_COMMENT" >/dev/null
    else ufw allow from "$src" to any port 3306 proto tcp comment "$FW_COMMENT" >/dev/null; fi
  done
}

# ----- argomenti -------------------------------------------------------------
cmd="${1:-help}"; shift || true
TSV=no; SITE=""; POS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tsv)  TSV=yes ;;
    --site) [[ $# -ge 2 ]] || die "--site richiede il sito"; SITE="${2,,}"; shift ;;
    -*)     die "Opzione sconosciuta: $1" ;;
    *)      POS+=("$1") ;;
  esac
  shift
done
a1="${POS[0]:-}"; a2="${POS[1]:-}"
row() { if [[ $TSV == yes ]]; then local IFS=$'\t'; echo "$*"; else printf "$FMT" "$@"; fi; }

case "$cmd" in
  db-list)
    FMT='%-32s %10s %7s  %s\n'
    [[ $TSV == yes ]] || row DATABASE MB TABELLE SITO
    sql "SELECT s.SCHEMA_NAME, ROUND(COALESCE(SUM(t.DATA_LENGTH+t.INDEX_LENGTH),0)/1048576,2), COUNT(t.TABLE_NAME)
         FROM information_schema.SCHEMATA s LEFT JOIN information_schema.TABLES t ON t.TABLE_SCHEMA=s.SCHEMA_NAME
         GROUP BY s.SCHEMA_NAME ORDER BY s.SCHEMA_NAME" |
    while IFS=$'\t' read -r name mb tables; do
      [[ "$PROTECTED_DB" == *" $name "* ]] && continue
      row "$name" "$mb" "$tables" "$(db_site "$name")"
    done ;;

  sysdb-list)
    FMT='%-24s %14s %7s  %s\n'
    [[ $TSV == yes ]] || row DATABASE BYTE TABELLE USO
    sql "SELECT s.SCHEMA_NAME, COALESCE(SUM(t.DATA_LENGTH+t.INDEX_LENGTH),0), COUNT(t.TABLE_NAME)
         FROM information_schema.SCHEMATA s LEFT JOIN information_schema.TABLES t ON t.TABLE_SCHEMA=s.SCHEMA_NAME
         GROUP BY s.SCHEMA_NAME ORDER BY s.SCHEMA_NAME" |
    while IFS=$'\t' read -r name bytes tables; do
      [[ "$PROTECTED_DB" == *" $name "* ]] || continue
      case "$name" in
        mysql)                       use="MariaDB: utenti, permessi e impostazioni" ;;
        information_schema)          use="MariaDB: informazioni sui database (virtuale)" ;;
        performance_schema)          use="MariaDB: statistiche di funzionamento (virtuale)" ;;
        sys)                         use="MariaDB: viste di diagnostica" ;;
        "${MAIL_DB_NAME:-mailserver}") use="Posta: domini, caselle e alias" ;;
        "${FTP_DB_NAME:-ftpserver}")   use="FTP: account e permessi" ;;
        "${DNS_DB_NAME:-powerdns}")    use="DNS: zone e record" ;;
        *)                           use="-" ;;
      esac
      row "$name" "$bytes" "$tables" "$use"
    done ;;

  db-add)
    need "$a1"
    if [[ -n "$SITE" ]]; then
      valid_domain "$SITE" && [[ -f "$(site_meta_file "$SITE")" ]] || die "Sito $SITE non trovato"
      [[ "$a1" =~ ^[a-z0-9_]{1,40}$ ]] || die "Nome non valido: $a1 (lettere minuscole, numeri e _)"
      prefix="$(db_name_for "$SITE")"
      a1="${prefix}_$a1"
      [[ ${#a1} -le 64 ]] || die "Nome troppo lungo: $a1 (massimo 64 caratteri)"
    fi
    valid_db "$a1"; not_protected_db "$a1"
    db_exists "$a1" && die "Il database $a1 esiste già"
    sql "CREATE DATABASE \`$a1\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
    if [[ -n "$SITE" ]]; then
      site_db_add "$SITE" "$a1"
      ok "Database $a1 creato per il sito $SITE"
    else
      ok "Database $a1 creato"
    fi
    echo "DATABASE=$a1" ;;

  db-del)
    need "$a1"; valid_db "$a1"; not_protected_db "$a1"
    db_exists "$a1" || die "Il database $a1 non esiste"
    site="$(db_site "$a1")"
    [[ -n "$site" ]] && warn "Il database è usato dal sito $site"
    ask_yes_no "Eliminare il database $a1 con tutti i dati?" n || exit 0
    sql "DROP DATABASE \`$a1\`"
    [[ -n "$site" ]] && site_db_del "$site" "$a1"
    ok "Database $a1 eliminato" ;;

  user-list)
    where=""
    if [[ -n "$a1" ]]; then valid_db "$a1"; where="AND $DB_NAME_SQL='$a1'"; fi
    FMT='%-32s %-40s %s\n'
    [[ $TSV == yes ]] || row UTENTE DATABASE "ACCESSO DALLA RETE"
    sql "SELECT u.User, COALESCE(GROUP_CONCAT(DISTINCT $DB_NAME_SQL ORDER BY $DB_NAME_SQL SEPARATOR ' '), '')
         FROM mysql.user u LEFT JOIN mysql.db d ON d.User=u.User AND d.Host=u.Host
         WHERE u.Host='localhost' $where GROUP BY u.User ORDER BY u.User" |
    while IFS=$'\t' read -r user dbs; do
      [[ "$PROTECTED_USER" == *" $user "* ]] && continue
      [[ -n "$a1" && -z "$dbs" ]] && continue
      nets=""
      while IFS= read -r h; do [[ -n "$h" ]] && nets+=" $(host_to_net "$h")"; done < <(remote_hosts "$user")
      nets="${nets# }"
      if [[ $TSV == yes ]]; then row "$user" "${dbs:--}" "${nets:--}"; else row "$user" "${dbs:--}" "${nets:-solo locale}"; fi
    done ;;

  user-add)
    need "$a1"; need "$a2"; valid_user "$a1"; valid_db "$a2"
    not_protected_user "$a1"; not_protected_db "$a2"
    db_exists "$a2" || die "Il database $a2 non esiste"
    user_exists "$a1" && die "L'utente $a1 esiste già: usa 'grant' per dargli accesso a $a2"
    pw="$(read_password)" || exit 1
    # _ e % sono jolly nel GRANT anche tra backtick: li proteggo per dare accesso
    # solo a questo database e non ad altri con nome simile.
    a2e="${a2//_/\\_}"
    sql "CREATE USER '$a1'@'localhost' IDENTIFIED BY '$pw';
         GRANT ALL PRIVILEGES ON \`$a2e\`.* TO '$a1'@'localhost'; FLUSH PRIVILEGES;"
    ok "Utente $a1 creato con accesso a $a2" ;;

  user-passwd)
    need "$a1"; valid_user "$a1"; not_protected_user "$a1"
    user_exists "$a1" || die "L'utente $a1 non esiste"
    pw="$(read_password)" || exit 1
    while IFS= read -r h; do
      sql "ALTER USER '$a1'@'$h' IDENTIFIED BY '$pw'"
    done < <(user_hosts "$a1")
    sql "FLUSH PRIVILEGES"
    ok "Password di $a1 aggiornata" ;;

  user-del)
    need "$a1"; valid_user "$a1"; not_protected_user "$a1"
    user_exists "$a1" || die "L'utente $a1 non esiste"
    ask_yes_no "Eliminare l'utente $a1?" n || exit 0
    while IFS= read -r h; do sql "DROP USER '$a1'@'$h'"; done < <(user_hosts "$a1")
    sql "FLUSH PRIVILEGES"
    fw_sync
    ok "Utente $a1 eliminato" ;;

  grant|revoke)
    need "$a1"; need "$a2"; valid_user "$a1"; valid_db "$a2"
    not_protected_user "$a1"; not_protected_db "$a2"
    user_exists "$a1" || die "L'utente $a1 non esiste"
    db_exists "$a2" || die "Il database $a2 non esiste"
    a2e="${a2//_/\\_}"   # _ e % sono jolly nel GRANT: li proteggo
    while IFS= read -r h; do
      if [[ $cmd == grant ]]; then
        sql "GRANT ALL PRIVILEGES ON \`$a2e\`.* TO '$a1'@'$h'"
      else
        # Tutte le forme in cui il permesso può essere registrato: anche senza la
        # protezione del _ (prima della 0.11.2)
        while IFS= read -r d; do
          [[ -n "$d" ]] && sql "REVOKE ALL PRIVILEGES ON \`$d\`.* FROM '$a1'@'$h'"
        done < <(sql "SELECT d.Db FROM mysql.db d WHERE d.User='$a1' AND d.Host='$h' AND $DB_NAME_SQL='$a2'")
      fi
    done < <(user_hosts "$a1")
    sql "FLUSH PRIVILEGES"
    if [[ $cmd == grant ]]; then ok "$a1 ora può accedere a $a2"; else ok "Accesso di $a1 a $a2 revocato"; fi ;;

  grants-fix)
    # Fino alla 0.14.0 host-add registrava il nome con le barre raddoppiate: l'utente
    # entrava dalla rete ma senza accesso al database. Lo ridò solo se l'utente ce l'ha
    # ancora in locale, altrimenti tolgo soltanto la voce sbagliata.
    n=0
    while IFS=$'\t' read -r user h bad name; do
      [[ -n "$user" && "$PROTECTED_USER" != *" $user "* ]] || continue
      if [[ -n "$(sql "SELECT 1 FROM mysql.db d WHERE d.User='$user' AND d.Host='localhost' AND $DB_NAME_SQL='$name' LIMIT 1")" ]]; then
        sql "GRANT ALL PRIVILEGES ON \`${name//_/\\_}\`.* TO '$user'@'$h'"
      fi
      sql "REVOKE ALL PRIVILEGES ON \`$bad\`.* FROM '$user'@'$h'"
      n=$((n + 1))
    done < <(sql "SELECT d.User, d.Host, d.Db, $DB_NAME_SQL FROM mysql.db d JOIN mysql.user u ON u.User=d.User AND u.Host=d.Host
                  WHERE d.Host<>'localhost' AND INSTR(d.Db, CONCAT(CHAR(92), CHAR(92)))>0")
    if (( n )); then sql "FLUSH PRIVILEGES"; ok "Accessi dalla rete riparati: $n"; else info "Nessun accesso dalla rete da riparare"; fi ;;

  host-add)
    need "$a1"; need "$a2"; valid_user "$a1"; not_protected_user "$a1"
    remote_on || die "L'accesso dall'esterno non è attivo: imposta DB_REMOTE=\"yes\" e lancia 'db-admin.sh remote-setup'"
    user_exists "$a1" || die "L'utente $a1 non esiste"
    host="$(net_to_host "$a2")" || exit 1
    [[ -z "$(sql "SELECT 1 FROM mysql.user WHERE User='$a1' AND Host='$host'")" ]] \
      || die "$a1 può già collegarsi da $(host_to_net "$host")"
    IFS=$'\t' read -r plugin auth < <(sql "SELECT plugin, authentication_string FROM mysql.user WHERE User='$a1' AND Host='localhost'")
    [[ -n "$auth" && "$plugin" =~ ^(mysql_native_password|ed25519|caching_sha2_password)$ ]] \
      || die "L'utente $a1 non ha una password utilizzabile da remoto"
    req=""; is_yes "${DB_REMOTE_REQUIRE_TLS:-yes}" && req="REQUIRE SSL"
    # Stessa password e stessi database dell'utente locale
    sql "CREATE USER '$a1'@'$host' IDENTIFIED VIA $plugin USING '$auth' $req"
    while IFS= read -r d; do
      # $d arriva già come pattern memorizzato in mysql.db (con _ già protetto): non lo ri-escapo
      [[ -n "$d" ]] && sql "GRANT ALL PRIVILEGES ON \`$d\`.* TO '$a1'@'$host'"
    done < <(sql "SELECT Db FROM mysql.db WHERE User='$a1' AND Host='localhost'")
    sql "FLUSH PRIVILEGES"
    fw_sync
    [[ "$host" == "%" ]] && warn "$a1 può collegarsi da qualsiasi indirizzo"
    ok "$a1 può collegarsi da $(host_to_net "$host")${req:+ (solo con TLS)}" ;;

  host-del)
    need "$a1"; need "$a2"; valid_user "$a1"; not_protected_user "$a1"
    host="$(net_to_host "$a2")" || exit 1
    [[ "$host" != localhost ]] || die "L'accesso locale non si toglie"
    [[ -n "$(sql "SELECT 1 FROM mysql.user WHERE User='$a1' AND Host='$host'")" ]] \
      || die "$a1 non ha accesso da $a2"
    sql "DROP USER '$a1'@'$host'; FLUSH PRIVILEGES;"
    fw_sync
    ok "$a1 non può più collegarsi da $(host_to_net "$host")" ;;

  remote-setup)
    if is_yes "${DB_REMOTE:-no}"; then
      bind="${DB_REMOTE_BIND:-0.0.0.0}"
      [[ "$bind" == "0.0.0.0" || "$bind" == "::" ]] || valid_ipv4 "$bind" || die "DB_REMOTE_BIND non valido: $bind"
      cn="${DB_REMOTE_HOSTNAME:-$(hostname -f)}"
      install -d -m 750 -o root -g mysql "$SSL_DIR"
      if [[ ! -f "$SSL_DIR/server-cert.pem" ]] || ! openssl x509 -checkend 2592000 -noout -in "$SSL_DIR/server-cert.pem" >/dev/null; then
        openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
          -keyout "$SSL_DIR/server-key.pem" -out "$SSL_DIR/server-cert.pem" -subj "/CN=$cn" \
          -addext "subjectAltName=DNS:$cn" 2>/dev/null
        chown root:mysql "$SSL_DIR/server-key.pem" "$SSL_DIR/server-cert.pem"
        chmod 640 "$SSL_DIR/server-key.pem"; chmod 644 "$SSL_DIR/server-cert.pem"
        ok "Certificato TLS per MariaDB creato ($SSL_DIR/server-cert.pem)"
      fi
      new="$(cat <<CNF
# Generato da db-admin.sh remote-setup (DB_REMOTE="yes")
[mysqld]
bind-address = $bind
ssl_cert = $SSL_DIR/server-cert.pem
ssl_key  = $SSL_DIR/server-key.pem
CNF
)"
      if [[ "$(cat "$REMOTE_CNF" 2>/dev/null)" != "$new" ]]; then
        echo "$new" >"$REMOTE_CNF"; chmod 644 "$REMOTE_CNF"
        systemctl restart mariadb || { rm -f "$REMOTE_CNF"; systemctl restart mariadb; die "MariaDB non riparte con l'accesso remoto: configurazione annullata"; }
      fi
      fw_sync
      ok "MariaDB raggiungibile sulla porta 3306 ($bind): solo gli utenti con una rete permessa (host-add)"
      command -v ufw >/dev/null && [[ "$(ufw status)" == *"Status: active"* ]] \
        || warn "ufw non attivo: la porta 3306 è aperta a tutti (gli utenti restano limitati alle loro reti)"
    else
      if [[ -f "$REMOTE_CNF" ]]; then
        rm -f "$REMOTE_CNF"; systemctl restart mariadb
        ok "Accesso dall'esterno disattivato: MariaDB ascolta solo in locale"
      else
        info "Accesso dall'esterno non attivo (DB_REMOTE=no)"
      fi
      fw_sync
    fi ;;

  help|-h|--help) usage 0 ;;
  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
