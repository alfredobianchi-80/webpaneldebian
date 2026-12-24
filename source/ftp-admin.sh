#!/usr/bin/env bash
# =============================================================================
# ftp-admin.sh - Gestione degli account FTPS (Pure-FTPd) e SFTP con chiave
# =============================================================================
# Uso: sudo ./ftp-admin.sh <comando> [argomenti] [opzioni]
#
# Account legati a un sito (scrivono come l'utente del dominio):
#   user-add    <utente> <host.dominio> [accesso]   crea l'account
#   user-access <utente> <accesso>                  cambia l'accesso
#       accesso: full           tutta la cartella del sito (predefinito)
#                httpdocs       solo httpdocs, lettura e modifica
#                httpdocs-ro    solo httpdocs, sola lettura
#                httpdocs-logs  httpdocs in lettura e modifica, logs in sola lettura
#                logs           solo logs, lettura e modifica
#                logs-ro        solo logs, sola lettura
#
# Account liberi (non legati a un sito, con uno o più percorsi):
#   free-add    <utente> [--rw PERCORSO]... [--ro PERCORSO]... [--create]
#               [--expires "AAAA-MM-GG HH:MM"] [--delete-after MINUTI]
#   path-add    <utente> <percorso> <ro|rw> [--create]
#   path-mode   <utente> <percorso> <ro|rw>
#   path-del    <utente> <percorso>                 (i file restano)
#       --create crea la cartella se manca (solo dentro FTP_DATA_ROOT)
#
# Account temporanei (creati nel pannello da utenti con diritti limitati):
#   free-add    <utente> --temp --by <utente del pannello> --expires ... --create \
#               --rw|--ro FTP_DATA_ROOT/temporanei/<utente>
#       solo quella cartella, scadenza obbligatoria entro FTP_TEMP_MAX_DAYS,
#       eliminazione 5 giorni dopo la scadenza
#   temp-list   <utente del pannello>               i suoi account (TSV)
#   temp-extend <utente> --by <utente del pannello> proroga di FTP_TEMP_MAX_DAYS, una volta sola
#       e solo da 2 giorni prima a 3 giorni dopo la scadenza; più tardi serve
#       un amministratore (user-expire)
#   temp-passwd <utente> --by <utente del pannello> password da stdin
#   temp-del    <utente> --by <utente del pannello> elimina l'account (i file restano)
#       --by con user-add e free-add registra chi ha creato l'account
#
# Scadenza (tutti gli account):
#   user-expire <utente> <"AAAA-MM-GG HH:MM"|never> [MINUTI]
#       alla scadenza l'account viene disattivato; MINUTI dopo la scadenza
#       viene eliminato (0 = subito, -1 = mai). Una nuova scadenza riattiva
#       un account scaduto.
#
# Tutti gli account:
#   user-passwd  <utente>          password da stdin o richiesta
#   user-key     <utente>          chiave pubblica SSH per SFTP, da stdin
#   user-key-del <utente>
#   user-enable  <utente> | user-disable <utente>
#                un account disattivato a mano non scade e non viene mai
#                eliminato in automatico; riattivandolo, se la scadenza è già
#                passata, scade al controllo successivo
#   user-del     <utente>          elimina l'account (i file restano)
#   user-show    <utente> [--tsv]
#   user-list    [host.dominio] [--tsv]
#   site-del     <host.dominio>    elimina gli account del sito e i percorsi
#                                  degli account liberi dentro il sito
#
# Manutenzione (usati da systemd e da 04-ftp-server.sh):
#   expire       disattiva ed elimina gli account scaduti (ogni minuto)
#   mount-all    ricrea le cartelle degli account (all'avvio)
#   rebuild      aggiorna account vecchi, utenti di sistema e cartelle
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
require_root
load_config

DB="${FTP_DB_NAME:-ftpserver}"
WEB_ROOT="${WEB_ROOT:-/home/web}"
ACC_ROOT="${FTP_ACCOUNTS_ROOT:-/srv/ftp-accounts}"
DATA_ROOT="${FTP_DATA_ROOT:-/srv/ftp}"
read -r -a FREE_ROOTS <<<"${FTP_FREE_ROOTS:-$DATA_ROOT $WEB_ROOT}"
KEY_DIR=/etc/ssh/ftp-keys
SFTP_CONF=/etc/ssh/sshd_config.d/50-ftp-sftp.conf
FTP_GROUP=ftp-users
SFTP_GROUP=sftp-keys
TAG="server-setup ftp"          # campo GECOS degli utenti di sistema creati qui
ACCESS_RE='^(full|httpdocs|httpdocs-ro|httpdocs-logs|logs|logs-ro)$'

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }
sql()   { mariadb -N -B "$DB" -e "$1"; }
q()     { local s="${1//\\/\\\\}"; s="${s//\'/\\\'}"; printf "'%s'" "$s"; }
need()  { [[ -n "${1:-}" ]] || usage 1; }
under() { [[ "$1" == "$2" || "$1" == "$2"/* ]]; }
valid_user() { [[ "$1" =~ ^[a-z0-9][a-z0-9._-]{2,31}$ ]]; }
exists() { [[ -n "$(sql "SELECT id FROM ftp_users WHERE username='$1'")" ]]; }
need_user() { need "$1"; valid_user "$1" && exists "$1" || die "Account $1 non trovato"; }
field()  { sql "SELECT IFNULL($2,'') FROM ftp_users WHERE username='$1'"; }
acc_dir() { echo "$ACC_ROOT/$1"; }

# ----- account temporanei (creati dal pannello da utenti con diritti limitati)
TEMP_DAYS="${FTP_TEMP_MAX_DAYS:-7}"
[[ "$TEMP_DAYS" =~ ^[1-9][0-9]{0,2}$ ]] || TEMP_DAYS=7
TEMP_DELETE_AFTER=7200          # minuti: eliminati 5 giorni dopo la scadenza
TEMP_EXTEND_DAYS=2              # la proroga è possibile solo se mancano meno di 2 giorni alla scadenza
TEMP_REVIVE_DAYS=3              # un account scaduto da più giorni lo riattiva solo un amministratore (user-expire)
TEMP_DIR=temporanei             # sottocartella di FTP_DATA_ROOT
valid_panel_user() { [[ "$1" =~ ^[A-Za-z0-9._-]{1,64}$ ]]; }
# Colonne aggiunte con la 0.13.0 e la 0.14.0: il pannello si può aggiornare senza rilanciare 04-ftp-server.sh
ensure_columns() {
  [[ -n "$(sql "SHOW COLUMNS FROM ftp_users LIKE 'extended'")" ]] && return 0
  sql "ALTER TABLE ftp_users
    ADD COLUMN IF NOT EXISTS created_by VARCHAR(64) NOT NULL DEFAULT '' COMMENT 'utente del pannello' AFTER created,
    ADD COLUMN IF NOT EXISTS temp       TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'account temporaneo' AFTER created_by"
  # Nella 0.13.0 il creatore era registrato solo per i temporanei
  sql "UPDATE ftp_users SET temp=1 WHERE created_by<>''
       ; ALTER TABLE ftp_users ADD COLUMN IF NOT EXISTS extended TINYINT(1) NOT NULL DEFAULT 0 COMMENT 'scadenza già prorogata' AFTER temp"
}
# check_temp <utente> <percorso>: solo la sua cartella, anche seguendo i collegamenti
check_temp() {
  [[ "$(realpath -m -- "$2")" == "$(realpath -m -- "$DATA_ROOT")/$TEMP_DIR/$1" ]] \
    || die "Percorso non ammesso per un account temporaneo: $2 (solo $DATA_ROOT/$TEMP_DIR/$1)"
}
# need_temp <utente>: account temporaneo creato dall'utente del pannello indicato con --by
need_temp() {
  need_user "$1"
  valid_panel_user "$BY" || die "Indica --by <utente del pannello>"
  ensure_columns
  [[ -n "$(sql "SELECT id FROM ftp_users WHERE username='$1' AND temp=1 AND BINARY created_by='$BY'")" ]] \
    || die "$1 non è un account temporaneo creato da $BY"
}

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
    p1="$(random_password 16)"; echo "Password generata: $p1" >&2
  fi
  [[ ${#p1} -ge 10 ]] || die "Password troppo corta (minimo 10 caratteri)"
  echo "$p1"
}
hash_password() { printf '%s' "$1" | openssl passwd -6 -stdin; }

# "AAAA-MM-GG HH:MM" (anche con T) -> valore SQL; never -> NULL
parse_expiry() {
  local v="${1/T/ }" ts
  if [[ -z "$v" || "$v" == never ]]; then echo NULL; return; fi
  [[ "$v" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}(:[0-9]{2})?$ ]] \
    || die "Scadenza non valida: $1 (formato AAAA-MM-GG HH:MM oppure never)"
  ts="$(date -d "$v" +%s 2>/dev/null)" || die "Data non valida: $1"
  (( ts > $(date +%s) )) || die "La scadenza deve essere nel futuro: $1"
  echo "'$(date -d "@$ts" '+%F %T')'"
}
parse_minutes() {
  [[ "$1" =~ ^(-1|0|[1-9][0-9]{0,6})$ ]] \
    || die "Minuti per l'eliminazione non validi: $1 (-1 = mai, 0 = subito, >0 minuti dopo la scadenza)"
  echo "$1"
}

# check_path <percorso> [crea]  -> stampa il percorso reale
# Ammessi solo percorsi dentro FTP_FREE_ROOTS e fuori dalle cartelle degli account.
check_path() {
  local p="$1" r root okroot=no
  [[ "$p" == /* ]] || die "Il percorso deve essere assoluto: $p"
  [[ "$p" != *$'\n'* && "$p" != *$'\t'* && "$p" != *"'"* && "$p" != *\\* ]] \
    || die "Carattere non ammesso nel percorso: $p"
  r="$(realpath -m -- "$p")"
  if [[ ! -e "$r" && "${2:-no}" == yes ]]; then
    under "$r" "$(realpath -m -- "$DATA_ROOT")" \
      || die "Posso creare cartelle solo dentro $DATA_ROOT: $p"
    mkdir -p -- "$r"; chmod 755 -- "$r"
    ok "Cartella creata: $r" >&2
  fi
  [[ -d "$r" ]] || die "Cartella inesistente: $p"
  r="$(realpath -e -- "$r")"
  for root in "${FREE_ROOTS[@]}"; do
    [[ -d "$root" ]] || continue
    under "$r" "$(realpath -e -- "$root")" && okroot=yes
  done
  [[ $okroot == yes ]] || die "Percorso non ammesso: $r (consentiti solo dentro: ${FREE_ROOTS[*]})"
  under "$r" "$(realpath -m -- "$ACC_ROOT")" && die "Percorso non ammesso: $r"
  echo "$r"
}

# Nessun percorso dello stesso account può contenerne un altro
check_overlap() {   # check_overlap <utente> <percorso>
  local p
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    if under "$2" "$p" || under "$p" "$2"; then
      die "Il percorso $2 si sovrappone a $p, già assegnato a $1"
    fi
  done < <(sql "SELECT path FROM ftp_paths WHERE username='$1'")
}

# ACL: l'utente di sistema dell'account libero legge (o modifica) il percorso
acl_grant() {    # acl_grant <percorso> <utente> <ro|rw>
  local perm=rX; [[ $3 == rw ]] && perm=rwX
  setfacl -R -P -m "u:$2:$perm,d:u:$2:$perm" -- "$1"
}
acl_revoke() {   # acl_revoke <percorso> <utente>
  [[ -d "$1" ]] || return 0
  setfacl -R -P -x "u:$2,d:u:$2" -- "$1" 2>/dev/null || true
}

# ----- utenti di sistema (servono per i permessi e per SFTP) ---------------
sys_tagged() { [[ "$(getent passwd "$1" | cut -d: -f5)" == "$TAG" ]]; }
name_free()  { ! getent passwd "$1" >/dev/null || sys_tagged "$1"; }
ensure_groups() {
  getent group "$FTP_GROUP" >/dev/null || groupadd -r "$FTP_GROUP"
  getent group "$SFTP_GROUP" >/dev/null || groupadd -r "$SFTP_GROUP"
}
# ensure_sysuser <utente> <uid|""> <gruppo>   uid vuoto = nuovo uid
ensure_sysuser() {
  local u=$1 uid=$2 grp=$3 cur
  ensure_groups
  if getent passwd "$u" >/dev/null; then
    sys_tagged "$u" || die "Esiste già un utente di sistema $u: scegli un altro nome"
    cur="$(id -u "$u")"
    if [[ -z "$uid" || "$cur" == "$uid" ]] && [[ "$(id -gn "$u")" == "$grp" ]]; then return 0; fi
    userdel -f "$u" >/dev/null 2>&1 || true
  fi
  # Home "/" = radice della cartella dell'account dopo il chroot SFTP;
  # password "*" = nessun accesso con password a SSH.
  if [[ -n "$uid" ]]; then
    useradd -K UID_MIN=100 -o -u "$uid" -g "$grp" -G "$SFTP_GROUP" -M -d / -s /usr/sbin/nologin -p '*' -c "$TAG" "$u"
  else
    useradd -g "$grp" -G "$SFTP_GROUP" -M -d / -s /usr/sbin/nologin -p '*' -c "$TAG" "$u"
  fi
}
drop_sysuser() {
  sys_tagged "$1" || return 0
  # -f: l'uid può essere usato dai processi PHP del sito (utente duplicato)
  userdel -f "$1" >/dev/null 2>&1 || warn "Utente di sistema $1 non eliminato"
}

# ----- cartella dell'account: $ACC_ROOT/<utente> con mount bind --------------
mounts_under() {   # elenco dei mount in <cartella> e sotto, dal più profondo
  findmnt -rn -o TARGET | awk -v d="$1" '$0==d || index($0, d "/")==1' | sort -r
}
tree_umount() {
  local m n=0
  while IFS= read -r m; do
    while mountpoint -q -- "$m" && (( n++ < 20 )); do
      umount -- "$m" 2>/dev/null || umount -l -- "$m"
    done
  done < <(mounts_under "$1")
}
tree_remove() {
  local d="$1"
  [[ -e "$d" ]] || return 0
  tree_umount "$d"
  [[ -z "$(mounts_under "$d")" ]] || die "Impossibile smontare le cartelle in $d"
  # Solo rmdir: non si cancella mai un file
  find "$d" -xdev -depth -type d -exec rmdir {} \; 2>/dev/null || true
  [[ ! -e "$d" ]] || warn "La cartella $d non è vuota: lasciata al suo posto"
}
bind() {   # bind <origine> <destinazione> <ro|rw>
  [[ -d "$2" ]] || install -d -m 755 -o root -g root -- "$2"
  mount --bind -- "$1" "$2"
  mount --make-private -- "$2"
  [[ $3 == ro ]] && mount -o remount,bind,ro -- "$2"
  return 0
}
# Il proprietario del sito legge i log (Apache li crea come root)
logs_acl() {   # logs_acl <cartella logs> <utente del sito> [rw]
  local perm=rX; [[ "${3:-}" == rw ]] && perm=rwX
  [[ -d "$1" ]] && setfacl -R -P -m "u:$2:$perm,d:u:$2:$perm" -- "$1"
  return 0
}
mount_name() {   # nome della sottocartella per un percorso, unico per l'account
  local u=$1 base n=1 name
  base="$(basename -- "$2")"; base="$(printf '%s' "$base" | tr -c 'A-Za-z0-9._-' '_')"; base="${base:0:48}"
  [[ "$base" =~ ^[._]*$ ]] && base="cartella"
  name="$base"
  while [[ -n "$(sql "SELECT id FROM ftp_paths WHERE username='$1' AND name=$(q "$name")")" ]]; do
    n=$((n + 1)); name="${base}_$n"
  done
  echo "$name"
}

tree_build() {   # ricrea da zero la cartella dell'account
  local u=$1 d kind site access sdir owner name path mode
  d="$(acc_dir "$u")"
  IFS=$'\t' read -r kind site access < <(sql "SELECT kind, site, access FROM ftp_users WHERE username='$u'")
  tree_remove "$d"
  install -d -m 755 -o root -g root "$ACC_ROOT" "$d"
  if [[ $kind == site ]]; then
    sdir="$(site_meta_get "$site" SITE_DIR)"; owner="$(site_meta_get "$site" USER)"
    if [[ -z "$sdir" || ! -d "$sdir" ]]; then warn "$u: cartella del sito $site mancante"; return 0; fi
    case "$access" in
      full)          bind "$sdir" "$d" rw; logs_acl "$sdir/logs" "$owner" ;;
      httpdocs)      bind "$sdir/httpdocs" "$d/httpdocs" rw ;;
      httpdocs-ro)   bind "$sdir/httpdocs" "$d/httpdocs" ro ;;
      httpdocs-logs) bind "$sdir/httpdocs" "$d/httpdocs" rw
                     bind "$sdir/logs" "$d/logs" ro; logs_acl "$sdir/logs" "$owner" ;;
      logs)          bind "$sdir/logs" "$d/logs" rw; logs_acl "$sdir/logs" "$owner" rw ;;
      logs-ro)       bind "$sdir/logs" "$d/logs" ro; logs_acl "$sdir/logs" "$owner" ;;
    esac
  else
    while IFS=$'\t' read -r name path mode; do
      if [[ ! -d "$path" ]]; then warn "$u: percorso mancante $path"; continue; fi
      bind "$path" "$d/$name" "$mode"
    done < <(sql "SELECT name, path, mode FROM ftp_paths WHERE username='$u' ORDER BY id")
  fi
}

# Chiude le sessioni FTP e SFTP aperte dall'account
kick() {
  local u=$1 pid acc
  if command -v pure-ftpwho >/dev/null; then
    while IFS='|' read -r pid acc _; do
      [[ "$acc" == "$u" && "$pid" =~ ^[0-9]+$ ]] && kill "$pid" 2>/dev/null
    done < <(pure-ftpwho -s 2>/dev/null || true)
  fi
  pkill -f "^sshd(-session)?: ${u//./\\.}(@| \\[)" 2>/dev/null || true
  return 0
}

# Allinea utente di sistema e chiave SFTP allo stato dell'account
sync_access() {   # sync_access <utente> [nokick]
  local u=$1 usable key tmp
  IFS=$'\t' read -r usable key < <(sql "SELECT active=1 AND expired=0 AND (expires IS NULL OR expires>NOW()),
    IFNULL(sftp_key,'') FROM ftp_users WHERE username='$u'")
  if getent passwd "$u" >/dev/null; then
    if [[ $usable == 1 ]]; then chage -E -1 "$u"; else chage -E 1 "$u"; fi
  fi
  if [[ $usable == 1 && -n "$key" ]]; then
    install -d -m 755 -o root -g root "$KEY_DIR"
    tmp="$(mktemp "$KEY_DIR/.tmp.XXXXXX")"
    printf '%s\n' "$key" >"$tmp"; chmod 644 "$tmp"; mv -f "$tmp" "$KEY_DIR/$u"
  else
    rm -f "$KEY_DIR/$u"
  fi
  [[ $usable == 1 || "${2:-}" == nokick ]] || kick "$u"
  return 0
}

delete_account() {   # elimina account, cartella e utente di sistema; i file restano
  local u=$1 path
  kick "$u"
  while IFS= read -r path; do
    [[ -n "$path" ]] && acl_revoke "$path" "$u"
  done < <(sql "SELECT path FROM ftp_paths WHERE username='$u'")
  tree_remove "$(acc_dir "$u")"
  rm -f "$KEY_DIR/$u"
  sql "DELETE FROM ftp_paths WHERE username='$u'; DELETE FROM ftp_users WHERE username='$u'"
  drop_sysuser "$u"
}

path_del() {   # path_del <utente> <percorso reale>
  local u=$1 p=$2 name t
  name="$(sql "SELECT name FROM ftp_paths WHERE username='$u' AND path=$(q "$p")")"
  [[ -n "$name" ]] || die "Il percorso $p non è assegnato a $u"
  t="$(acc_dir "$u")/$name"
  tree_umount "$t"
  [[ -z "$(mounts_under "$t")" ]] || die "Impossibile smontare $t"
  rmdir -- "$t" 2>/dev/null || true
  acl_revoke "$p" "$u"
  sql "DELETE FROM ftp_paths WHERE username='$u' AND path=$(q "$p")"
}

access_label() {
  case "$1" in
    full)          echo "tutto il sito" ;;
    httpdocs)      echo "httpdocs (lettura e modifica)" ;;
    httpdocs-ro)   echo "httpdocs (sola lettura)" ;;
    httpdocs-logs) echo "httpdocs (lettura e modifica) + logs (sola lettura)" ;;
    logs)          echo "logs (lettura e modifica)" ;;
    logs-ro)       echo "logs (sola lettura)" ;;
    *)             echo "$1" ;;
  esac
}

# ----- argomenti -------------------------------------------------------------
cmd="${1:-help}"; shift || true
TSV=no; CREATE=no; TEMP=no; BY=""; EXPIRES=""; DEL_AFTER=""; PATHS=(); MODES=(); POS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tsv)    TSV=yes ;;
    --create) CREATE=yes ;;
    --temp)   TEMP=yes ;;
    --rw|--ro|--expires|--delete-after|--by)
      [[ $# -ge 2 ]] || die "$1 richiede un valore"
      case "$1" in
        --rw|--ro)      PATHS+=("$2"); MODES+=("${1#--}") ;;
        --expires)      EXPIRES="$2" ;;
        --delete-after) DEL_AFTER="$2" ;;
        --by)           BY="$2" ;;
      esac
      shift ;;
    -1)       POS+=("$1") ;;
    -*)       die "Opzione sconosciuta: $1" ;;
    *)        POS+=("$1") ;;
  esac
  shift
done
a1="${POS[0]:-}"; a1="${a1,,}"
a2="${POS[1]:-}"
a3="${POS[2]:-}"
[[ -z "$a1" || "$a1" =~ ^[a-z0-9._-]+$ ]] || die "Carattere non ammesso in: $a1"

case "$cmd" in
  user-add)
    need "$a1"; need "$a2"; a2="${a2,,}"; acc="${a3:-full}"
    valid_user "$a1" || die "Nome utente non valido (3-32 caratteri: lettere minuscole, numeri, . _ -)"
    exists "$a1" && die "L'account $a1 esiste già"
    name_free "$a1" || die "Esiste già un utente di sistema $a1: scegli un altro nome"
    [[ "$acc" =~ $ACCESS_RE ]] || die "Accesso non valido: $acc (full, httpdocs, httpdocs-ro, httpdocs-logs, logs, logs-ro)"
    valid_domain "$a2" && [[ -f "$(site_meta_file "$a2")" ]] || die "Sito $a2 non trovato (crealo con add-site.sh)"
    sdir="$(site_meta_get "$a2" SITE_DIR)"; owner="$(site_meta_get "$a2" USER)"
    [[ -d "$sdir" ]] || die "Cartella del sito mancante: $sdir"
    uid="$(id -u "$owner")"; gid="$(getent group www-data | cut -d: -f3)"
    [[ -z "$BY" ]] || valid_panel_user "$BY" || die "Utente del pannello non valido"
    ensure_columns
    pw="$(read_password)" || exit 1
    h="$(hash_password "$pw")"
    ensure_sysuser "$a1" "$uid" www-data
    sql "INSERT INTO ftp_users (username,password,kind,site,access,dir,uid,gid)
         VALUES ('$a1','$h','site','$a2','$acc','$(acc_dir "$a1")',$uid,$gid)"
    sql "UPDATE ftp_users SET created_by='$BY' WHERE username='$a1'"
    tree_build "$a1"; sync_access "$a1"
    ok "Account FTP $a1 creato per $a2: $(access_label "$acc")" ;;

  user-access)
    need_user "$a1"; need "$a2"
    [[ "$(field "$a1" kind)" == site ]] || die "$a1 è un account libero: usa path-add, path-mode e path-del"
    [[ "$a2" =~ $ACCESS_RE ]] || die "Accesso non valido: $a2 (full, httpdocs, httpdocs-ro, httpdocs-logs, logs, logs-ro)"
    sql "UPDATE ftp_users SET access='$a2' WHERE username='$a1'"
    kick "$a1"; tree_build "$a1"
    ok "$a1: accesso a $(access_label "$a2")" ;;

  free-add)
    need "$a1"
    valid_user "$a1" || die "Nome utente non valido (3-32 caratteri: lettere minuscole, numeri, . _ -)"
    exists "$a1" && die "L'account $a1 esiste già"
    name_free "$a1" || die "Esiste già un utente di sistema $a1: scegli un altro nome"
    exp="$(parse_expiry "$EXPIRES")" || exit 1
    if [[ $TEMP == yes ]]; then
      valid_panel_user "$BY" || die "Un account temporaneo richiede --by <utente del pannello>"
      [[ $exp != NULL ]] || die "Un account temporaneo deve avere una scadenza"
      (( $(date -d "${exp//\'/}" +%s) <= $(date +%s) + TEMP_DAYS * 86400 )) \
        || die "La scadenza può essere al massimo tra $TEMP_DAYS giorni"
      [[ ${#PATHS[@]} -eq 1 ]] || die "Un account temporaneo ha un solo percorso"
      check_temp "$a1" "${PATHS[0]}"
      DEL_AFTER=$TEMP_DELETE_AFTER
    fi
    [[ -z "$BY" ]] || valid_panel_user "$BY" || die "Utente del pannello non valido"
    ensure_columns
    da="$(parse_minutes "${DEL_AFTER:--1}")" || exit 1
    real=()
    for i in "${!PATHS[@]}"; do
      r="$(check_path "${PATHS[$i]}" "$CREATE")" || exit 1
      for o in "${real[@]}"; do
        if under "$r" "$o" || under "$o" "$r"; then die "I percorsi $r e $o si sovrappongono"; fi
      done
      real+=("$r")
    done
    pw="$(read_password)" || exit 1
    h="$(hash_password "$pw")"
    ensure_sysuser "$a1" "" "$FTP_GROUP"
    uid="$(id -u "$a1")"; gid="$(getent group "$FTP_GROUP" | cut -d: -f3)"
    sql "INSERT INTO ftp_users (username,password,kind,site,access,dir,uid,gid,expires,delete_after)
         VALUES ('$a1','$h','free','','','$(acc_dir "$a1")',$uid,$gid,$exp,$da)"
    sql "UPDATE ftp_users SET created_by='$BY', temp=$([[ $TEMP == yes ]] && echo 1 || echo 0) WHERE username='$a1'"
    for i in "${!real[@]}"; do
      n="$(mount_name "$a1" "${real[$i]}")"
      sql "INSERT INTO ftp_paths (username,name,path,mode) VALUES ('$a1',$(q "$n"),$(q "${real[$i]}"),'${MODES[$i]}')"
      acl_grant "${real[$i]}" "$a1" "${MODES[$i]}"
    done
    tree_build "$a1"; sync_access "$a1"
    ok "Account libero $a1 creato con ${#real[@]} percorsi${EXPIRES:+, scade il $EXPIRES}" ;;

  temp-list)
    by="${POS[0]:-}"; valid_panel_user "$by" || die "Utente del pannello non valido"
    ensure_columns
    now="$(date +%s)"
    printf 'limits\t%s\t%s\t%s\n' "$TEMP_DAYS" "$(date -d "@$now" '+%F %H:%M')" "$(date -d "@$((now + TEMP_DAYS * 86400))" '+%F %H:%M')"
    sql "SELECT 'account', u.username, u.active, u.expired, IFNULL(DATE_FORMAT(u.expires,'%Y-%m-%d %H:%i'),'-'),
        u.delete_after, DATE_FORMAT(u.created,'%Y-%m-%d %H:%i'), IFNULL(p.path,'-'), IFNULL(p.mode,'-'), u.extended,
        CASE WHEN u.expires <= NOW() - INTERVAL $TEMP_REVIVE_DAYS DAY THEN 'late'
          WHEN u.extended=0 AND u.expires < NOW() + INTERVAL $TEMP_EXTEND_DAYS DAY THEN 'yes' ELSE 'no' END,
        IFNULL(DATE_FORMAT(u.expires - INTERVAL $TEMP_EXTEND_DAYS DAY,'%Y-%m-%d %H:%i'),'-')
      FROM ftp_users u LEFT JOIN ftp_paths p ON p.username=u.username
      WHERE u.temp=1 AND BINARY u.created_by='$by' ORDER BY u.created DESC, u.username, p.id" ;;

  temp-extend)
    need_temp "$a1"
    IFS=$'\t' read -r ext old new future near late from < <(sql "SELECT extended, IFNULL(expires,'-'), IFNULL(expires + INTERVAL $TEMP_DAYS DAY,'-'),
      IFNULL(expires + INTERVAL $TEMP_DAYS DAY > NOW(),0), IFNULL(expires < NOW() + INTERVAL $TEMP_EXTEND_DAYS DAY,0),
      IFNULL(expires <= NOW() - INTERVAL $TEMP_REVIVE_DAYS DAY,0),
      IFNULL(DATE_FORMAT(expires - INTERVAL $TEMP_EXTEND_DAYS DAY,'%d/%m/%Y %H:%i'),'-') FROM ftp_users WHERE username='$a1'")
    [[ $ext == 0 ]] || die "La scadenza di $a1 è già stata prorogata una volta: per altro tempo chiedi a un amministratore"
    [[ $old != - ]] || die "$a1 non ha una scadenza"
    [[ $near == 1 ]] || die "La scadenza di $a1 si può prorogare solo quando mancano meno di $TEMP_EXTEND_DAYS giorni: dal $from"
    [[ $late == 0 && $future == 1 ]] || die "$a1 è scaduto da troppo tempo (limite: $TEMP_REVIVE_DAYS giorni): può riattivarlo solo un amministratore"
    # Un account già scaduto torna attivo; uno disattivato a mano da un amministratore resta disattivato
    sql "UPDATE ftp_users SET active=IF(expired=1,1,active), expired=0, expires='$new', extended=1 WHERE username='$a1' AND extended=0"
    sync_access "$a1"
    ok "$a1: scadenza prorogata al $new" ;;

  temp-passwd)
    need_temp "$a1"
    pw="$(read_password)" || exit 1
    h="$(hash_password "$pw")"
    sql "UPDATE ftp_users SET password='$h' WHERE username='$a1'"
    ok "Password di $a1 aggiornata" ;;

  temp-del)
    need_temp "$a1"
    ask_yes_no "Eliminare l'account FTP $a1?" n || exit 0
    delete_account "$a1"
    ok "Account $a1 eliminato (i file restano)" ;;

  path-add)
    need_user "$a1"; need "$a2"
    [[ "$(field "$a1" kind)" == free ]] || die "$a1 è legato a un sito: usa user-access"
    [[ "$a3" =~ ^(ro|rw)$ ]] || die "Tipo di accesso non valido: $a3 (ro oppure rw)"
    r="$(check_path "$a2" "$CREATE")" || exit 1
    check_overlap "$a1" "$r"
    n="$(mount_name "$a1" "$r")"
    sql "INSERT INTO ftp_paths (username,name,path,mode) VALUES ('$a1',$(q "$n"),$(q "$r"),'$a3')"
    acl_grant "$r" "$a1" "$a3"
    install -d -m 755 -o root -g root "$(acc_dir "$a1")"
    bind "$r" "$(acc_dir "$a1")/$n" "$a3"
    ok "$a1: aggiunto $r ($([[ $a3 == ro ]] && echo "sola lettura" || echo "lettura e modifica"))" ;;

  path-mode)
    need_user "$a1"; need "$a2"
    [[ "$a3" =~ ^(ro|rw)$ ]] || die "Tipo di accesso non valido: $a3 (ro oppure rw)"
    r="$(realpath -m -- "$a2")"
    n="$(sql "SELECT name FROM ftp_paths WHERE username='$a1' AND path=$(q "$r")")"
    [[ -n "$n" ]] || die "Il percorso $r non è assegnato a $a1"
    sql "UPDATE ftp_paths SET mode='$a3' WHERE username='$a1' AND path=$(q "$r")"
    acl_revoke "$r" "$a1"; acl_grant "$r" "$a1" "$a3"
    t="$(acc_dir "$a1")/$n"
    if mountpoint -q -- "$t"; then mount -o "remount,bind,$a3" -- "$t"; else bind "$r" "$t" "$a3"; fi
    ok "$a1: $r ora in $([[ $a3 == ro ]] && echo "sola lettura" || echo "lettura e modifica")" ;;

  path-del)
    need_user "$a1"; need "$a2"
    path_del "$a1" "$(realpath -m -- "$a2")"
    ok "$a1: percorso $a2 rimosso (i file restano)" ;;

  user-expire)
    need_user "$a1"; need "$a2"
    exp="$(parse_expiry "$a2")" || exit 1
    set_da=""
    if [[ -n "$a3" ]]; then da="$(parse_minutes "$a3")" || exit 1; set_da=", delete_after=$da"; fi
    # Un account scaduto torna attivo con la nuova scadenza
    sql "UPDATE ftp_users SET active=IF(expired=1,1,active), expired=0, expires=$exp $set_da WHERE username='$a1'"
    sync_access "$a1"
    if [[ $exp == NULL ]]; then ok "$a1: nessuna scadenza"; else ok "$a1: scade il ${exp//\'/}"; fi ;;

  user-passwd)
    need_user "$a1"
    pw="$(read_password)" || exit 1
    h="$(hash_password "$pw")"
    sql "UPDATE ftp_users SET password='$h' WHERE username='$a1'"
    ok "Password di $a1 aggiornata" ;;

  user-key)
    need_user "$a1"
    line="$(grep -v '^[[:space:]]*\(#.*\)\{0,1\}$' | head -n 2 || true)"
    [[ -n "$line" ]] || die "Nessuna chiave ricevuta su stdin"
    [[ "$line" != *$'\n'* ]] || die "Inserisci una sola chiave"
    read -r ktype kdata kcomment <<<"$line"
    [[ "$ktype" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com)$ ]] \
      || die "Tipo di chiave non ammesso: $ktype (usa ssh-ed25519, ecdsa o ssh-rsa, senza opzioni)"
    [[ "$kdata" =~ ^[A-Za-z0-9+/]+=*$ ]] || die "Chiave non valida"
    kcomment="$(printf '%s' "${kcomment:-}" | tr -cd 'A-Za-z0-9@._ -' | cut -c1-80)"
    key="$ktype $kdata${kcomment:+ $kcomment}"
    fp="$(ssh-keygen -l -f /dev/stdin <<<"$key" 2>/dev/null)" || die "Chiave non valida"
    if [[ $ktype == ssh-rsa && "${fp%% *}" -lt 2048 ]]; then die "Chiave RSA troppo corta (minimo 2048 bit)"; fi
    sql "UPDATE ftp_users SET sftp_key=$(q "$key") WHERE username='$a1'"
    sync_access "$a1"
    ok "Chiave SFTP di $a1 impostata: $fp"
    [[ -f "$SFTP_CONF" ]] || warn "SFTP non è attivo: imposta FTP_SFTP=\"yes\" e rilancia 04-ftp-server.sh" ;;

  user-key-del)
    need_user "$a1"
    sql "UPDATE ftp_users SET sftp_key=NULL WHERE username='$a1'"
    sync_access "$a1"; kick "$a1"
    ok "Chiave SFTP di $a1 rimossa" ;;

  user-enable|user-disable)
    need_user "$a1"
    if [[ $cmd == user-enable ]]; then
      [[ "$(field "$a1" expired)" == 1 ]] \
        && die "L'account $a1 è scaduto: per riattivarlo imposta una nuova scadenza (user-expire)"
      sql "UPDATE ftp_users SET active=1 WHERE username='$a1'"
      sync_access "$a1"; ok "$a1 attivato"
    else
      sql "UPDATE ftp_users SET active=0 WHERE username='$a1'"
      sync_access "$a1"; ok "$a1 disattivato (non verrà eliminato in automatico finché resta disattivato)"
    fi ;;

  user-del)
    need_user "$a1"
    ask_yes_no "Eliminare l'account FTP $a1?" n || exit 0
    delete_account "$a1"
    ok "Account $a1 eliminato (i file restano)" ;;

  user-show)
    need_user "$a1"
    ensure_columns
    IFS=$'\t' read -r u kind site access active expired expires da created by temp ext key < <(sql "SELECT username, kind,
      IF(site='','-',site), IF(access='','-',access), active, expired,
      IFNULL(DATE_FORMAT(expires,'%Y-%m-%d %H:%i'),'-'), delete_after,
      DATE_FORMAT(created,'%Y-%m-%d %H:%i'), IF(created_by='','-',created_by), temp, extended, IFNULL(sftp_key,'') FROM ftp_users WHERE username='$a1'")
    fp=""; [[ -n "$key" ]] && fp="$(ssh-keygen -l -f /dev/stdin <<<"$key" 2>/dev/null || true)"
    if [[ $TSV == yes ]]; then
      printf 'account\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$u" "$kind" "$site" "$access" "$active" "$expired" "$expires" "$da" "$created" "$by" "$temp" "$ext"
      [[ -n "$fp" ]] && printf 'key\t%s\n' "$fp"
      sql "SELECT 'path', name, path, mode FROM ftp_paths WHERE username='$a1' ORDER BY id"
    else
      echo "Account:     $u ($([[ $kind == site ]] && echo "sito $site" || echo libero))"
      [[ $kind == site ]] && echo "Accesso:     $(access_label "$access")"
      echo "Stato:       $([[ $expired == 1 ]] && echo scaduto || { [[ $active == 1 ]] && echo attivo || echo disattivato; })"
      echo "Scadenza:    ${expires/#-/nessuna}"
      if [[ $temp == 1 ]]; then echo "Proroga:     $([[ $ext == 1 ]] && echo "già prorogata da chi ha creato l'account" || echo "non prorogata")"; fi
      echo "Eliminazione: $(case "$da" in -1) echo mai ;; 0) echo "alla scadenza" ;; *) echo "$da minuti dopo la scadenza" ;; esac)"
      echo "Creato:      $created$([[ $by == - ]] || echo " da $by")$([[ $temp == 0 ]] || echo " (temporaneo)")"
      echo "Chiave SFTP: ${fp:-nessuna}"
      echo "Cartella:    $(acc_dir "$u")"
      if [[ $kind == free ]]; then
        echo "Percorsi:"
        sql "SELECT CONCAT('  /', name, '  ->  ', path, '  (', IF(mode='ro','sola lettura','lettura e modifica'), ')')
             FROM ftp_paths WHERE username='$a1' ORDER BY id"
      fi
    fi ;;

  user-list)
    where=""
    if [[ -n "$a1" ]]; then valid_domain "$a1" || die "Sito non valido: $a1"; where="WHERE u.site='$a1'"; fi
    ensure_columns
    # I campi vuoti escono come "-" (il tab consecutivo verrebbe unito da read)
    query="SELECT u.username, u.kind, IF(u.site='','-',u.site), IF(u.access='','-',u.access), u.active, u.expired,
        IFNULL(DATE_FORMAT(u.expires,'%Y-%m-%d %H:%i'),'-'),
        (SELECT COUNT(*) FROM ftp_paths p WHERE p.username=u.username),
        IF(IFNULL(u.sftp_key,'')='','no','yes'), u.delete_after, DATE_FORMAT(u.created,'%Y-%m-%d %H:%i'),
        IF(u.created_by='','-',u.created_by), u.temp
      FROM ftp_users u $where ORDER BY u.kind DESC, u.site, u.username"
    if [[ $TSV == yes ]]; then
      sql "$query"
    else
      printf '%-20s %-8s %-26s %-14s %-11s %-17s %s\n' UTENTE TIPO SITO ACCESSO STATO SCADENZA SFTP
      while IFS=$'\t' read -r u kind site access active expired expires np key _; do
        st=attivo; [[ $active == 1 ]] || st=disattivo; [[ $expired == 1 ]] && st=scaduto
        [[ $kind == free ]] && { site="-"; access="$np percorsi"; }
        printf '%-20s %-8s %-26s %-14s %-11s %-17s %s\n' "$u" "$kind" "$site" "$access" "$st" "$expires" "$key"
      done < <(sql "$query")
    fi ;;

  site-del)
    need "$a1"; valid_domain "$a1" || die "Sito non valido: $a1"
    while IFS= read -r u; do
      [[ -n "$u" ]] && delete_account "$u" && ok "Account $u eliminato"
    done < <(sql "SELECT username FROM ftp_users WHERE site='$a1' AND kind='site'")
    sdir="$(site_meta_get "$a1" SITE_DIR)"
    if [[ -n "$sdir" ]]; then
      while IFS=$'\t' read -r u p; do
        [[ -n "$u" ]] || continue
        path_del "$u" "$p"; ok "Account $u: percorso $p rimosso"
      done < <(sql "SELECT username, path FROM ftp_paths WHERE path=$(q "$sdir") OR path LIKE $(q "$sdir/%")")
    fi
    ok "Account FTP del sito $a1 eliminati" ;;

  expire)
    # Scaduti adesso: disattivati e disconnessi. Gli account disattivati a mano
    # (active=0) restano come sono: niente scadenza e niente eliminazione
    while IFS= read -r u; do
      [[ -n "$u" ]] || continue
      sql "UPDATE ftp_users SET expired=1, active=0 WHERE username='$u'"
      sync_access "$u"; _log INFO "Account FTP $u scaduto e disattivato"
    done < <(sql "SELECT username FROM ftp_users WHERE active=1 AND expired=0 AND expires IS NOT NULL AND expires<=NOW()")
    # Scaduti da più di delete_after minuti: eliminati
    while IFS= read -r u; do
      [[ -n "$u" ]] || continue
      delete_account "$u"; _log INFO "Account FTP $u eliminato dopo la scadenza"
    done < <(sql "SELECT username FROM ftp_users WHERE expired=1 AND delete_after>=0
                  AND expires + INTERVAL delete_after MINUTE <= NOW()") ;;

  mount-all|rebuild)
    ensure_groups
    install -d -m 755 -o root -g root "$ACC_ROOT"
    if [[ $cmd == rebuild ]]; then
      ensure_columns
      # Account creati con la versione precedente: cartella diretta del sito
      while IFS=$'\t' read -r u site dir; do
        [[ -n "$u" ]] || continue
        acc=full; [[ "$dir" == */httpdocs ]] && acc=httpdocs
        sql "UPDATE ftp_users SET kind='site', access='$acc', dir='$(acc_dir "$u")' WHERE username='$u'"
        info "Account $u ($site) aggiornato: accesso $(access_label "$acc")"
      done < <(sql "SELECT username, site, dir FROM ftp_users WHERE dir NOT LIKE $(q "$ACC_ROOT/%")")
    fi
    bash "$0" expire || warn "Controllo delle scadenze non riuscito"
    while IFS=$'\t' read -r u kind site; do
      [[ -n "$u" ]] || continue
      if [[ $cmd == rebuild ]]; then
        if ! name_free "$u"; then
          warn "$u: esiste un utente di sistema con lo stesso nome, SFTP non disponibile per questo account"
        elif [[ $kind == site ]]; then
          owner="$(site_meta_get "$site" USER)"
          if [[ -n "$owner" ]] && id "$owner" &>/dev/null; then
            ensure_sysuser "$u" "$(id -u "$owner")" www-data
            sql "UPDATE ftp_users SET uid=$(id -u "$owner") WHERE username='$u'"
          fi
        else
          ensure_sysuser "$u" "" "$FTP_GROUP"
        fi
      fi
      tree_build "$u" || warn "$u: cartella non preparata"
      sync_access "$u" nokick
    done < <(sql "SELECT username, kind, site FROM ftp_users")
    if [[ $cmd == rebuild ]]; then ok "Account FTP aggiornati"; fi ;;

  help|-h|--help) usage 0 ;;
  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
