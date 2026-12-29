#!/usr/bin/env bash
# =============================================================================
# file-admin.sh - File dei siti e delle app Docker (usato dal pannello)
# =============================================================================
# Uso: sudo ./file-admin.sh <comando> [<elemento> argomenti...]
#
# Elementi
#   site:<host.dominio>     cartella httpdocs del sito
#   logs:<host.dominio>     cartella logs del sito, in sola lettura
#   docker:<app>            cartella dell'app Docker (compose.yaml non modificabile)
#   ftp:<numero>            percorso di uno o più account FTP liberi (il numero è
#                           quello mostrato da "elements"); dentro i log di un
#                           sito resta in sola lettura
#
# Comandi (i percorsi sono relativi alla cartella dell'elemento, "" = radice)
#   elements                                elenco degli elementi
#   list   <elemento> <cartella> [max] [testo]   contenuto (campi separati da NUL)
#   dirs   <elemento> <cartella>            sottocartelle (separate da NUL)
#   sizes  <elemento> <cartella> <all|one>  dimensione delle sottocartelle, o solo della cartella (al massimo 15 e 50 secondi)
#   count  <elemento> <cartella> <nomi...>  numero di file, cartelle e byte
#   get    <elemento> <cartella> <nome>     dimensione (prima riga) e contenuto
#   zip    <elemento> <cartella> <nomi...>  "zip" (prima riga) e archivio
#   mkdir  <elemento> <cartella> <nome>
#   rename <elemento> <cartella> <nome> <nuovo nome>
#   mv     <elemento> <cartella> <destinazione> <nomi...>
#   rm     <elemento> <cartella> <nomi...>
#   upload-start|upload-chunk|upload-finish|extract|upload-abort   (pannello)
#   unpack <elemento> <cartella> <archivio> <sottocartella> <skip|overwrite>
#                                           decomprime un archivio nella cartella o in
#                                           una sottocartella, creata se manca ("" = nella
#                                           cartella): zip, tar (anche gz, bz2, xz, zst),
#                                           gz, bz2, xz, zst
#   read   <elemento> <cartella> <nome>     file di testo: dati (prima riga) e contenuto
#   write  <elemento> <cartella> <nome> <sha256|force> <byte>
#                                           riscrive un file di testo (contenuto da stdin)
#   cleanup                                 elimina i caricamenti interrotti da
#                                           più di un giorno (timer giornaliero)
#
# Ogni operazione gira in un ambiente isolato (bubblewrap) in cui esiste solo
# la cartella dell'elemento: un collegamento simbolico verso il resto del server
# non porta da nessuna parte. Nei siti si lavora come utente del sito, nei log
# in sola lettura, nelle app Docker e nei percorsi FTP come root con i soli
# privilegi sui file (i file appartengono a utenti diversi).
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
require_root
load_config

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

APPS_DIR="${DOCKER_APPS_DIR:-/opt/docker-apps}"
num() { [[ "$1" =~ ^[1-9][0-9]{0,8}$ ]] || die "$2 non valido in server.conf: $1"; echo "$1"; }
MAX_UPLOAD="$(num "${FILES_MAX_UPLOAD_MB:-1024}" FILES_MAX_UPLOAD_MB)"
MAX_ZIP="$(num "${FILES_MAX_ZIP_MB:-2048}" FILES_MAX_ZIP_MB)"
MAX_EXTRACT="$(num "${FILES_MAX_EXTRACT_MB:-2048}" FILES_MAX_EXTRACT_MB)"
MAX_EDIT="$(num "${FILES_MAX_EDIT_MB:-2}" FILES_MAX_EDIT_MB)"
MAX_FILES="$(num "${FILES_MAX_EXTRACT_FILES:-50000}" FILES_MAX_EXTRACT_FILES)"

site_list() {
  local f
  for f in "$SITES_META_DIR"/*.conf; do [[ -f "$f" ]] && basename "$f" .conf; done
  return 0
}
app_list() {
  local f a
  for f in "$APPS_DIR"/*/compose.yaml; do
    [[ -f "$f" ]] || continue
    a="$(basename "$(dirname "$f")")"
    [[ "$a" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]] && echo "$a"
  done
  return 0
}

# ----- percorsi degli account FTP liberi -------------------------------------
FTP_DB="${FTP_DB_NAME:-ftpserver}"
FTP_ACC_ROOT="${FTP_ACCOUNTS_ROOT:-/srv/ftp-accounts}"
under() { [[ "$1" == "$2" || "$1" == "$2"/* ]]; }
ftp_on() { [[ -f /etc/pure-ftpd/db/mysql.conf ]] && command -v mariadb >/dev/null; }
# Un percorso assegnato a più account è un solo elemento: id <tab> percorso <tab> account
ftp_paths() {
  ftp_on || return 0
  mariadb -N -B "$FTP_DB" -e "SELECT MIN(id), path, GROUP_CONCAT(CONCAT(username,' (',mode,')') ORDER BY username SEPARATOR ', ')
    FROM ftp_paths GROUP BY path ORDER BY path"
}
# Cartelle dei siti, lette una volta sola: SITE_DIRS[host.dominio]=cartella
declare -A SITE_DIRS=()
load_site_dirs() {
  local s d
  [[ ${#SITE_DIRS[@]} -eq 0 ]] || return 0
  while IFS= read -r s; do
    [[ -n "$s" ]] || continue
    d="$(site_meta_get "$s" SITE_DIR)"
    if [[ -n "$d" ]]; then SITE_DIRS[$s]="$d"; fi
  done < <(site_list)
}
# ftp_state <percorso>: ok | ro (log di un sito) | missing | covered (contiene
# siti, app o cartelle degli account, oppure la parte riservata di un sito) |
# =<elemento> (è proprio la cartella di un sito, dei suoi log o di un'app)
ftp_state() {
  local path="$1" s dir a
  [[ -d "$path" && ! -L "$path" && "$(realpath -e -- "$path")" == "$path" ]] || { echo missing; return; }
  load_site_dirs
  for s in "${!SITE_DIRS[@]}"; do
    dir="${SITE_DIRS[$s]}"
    if [[ "$path" == "$dir/httpdocs" ]]; then echo "=site:$s"; return; fi
    if [[ "$path" == "$dir/logs" ]]; then echo "=logs:$s"; return; fi
    if under "$path" "$dir/httpdocs"; then echo ok; return; fi
    if under "$path" "$dir/logs"; then echo ro; return; fi
    if under "$path" "$dir" || under "$dir" "$path"; then echo covered; return; fi
  done
  if [[ "$path" == "$APPS_DIR"/* ]]; then
    a="${path#"$APPS_DIR"/}"
    if [[ "$a" != */* && -f "$path/compose.yaml" ]]; then echo "=docker:$a"; else echo covered; fi
    return
  fi
  if under "$APPS_DIR" "$path" || under "$FTP_ACC_ROOT" "$path" || under "$path" "$FTP_ACC_ROOT"; then echo covered; return; fi
  echo ok
}
in_site() {   # vero se il percorso è dentro httpdocs di un sito
  local dir
  load_site_dirs
  for dir in "${SITE_DIRS[@]}"; do
    if under "$1" "$dir/httpdocs"; then return 0; fi
  done
  return 1
}
# Cartella da montare nell'ambiente isolato. Se un utente (di un sito o FTP) può
# modificare una cartella superiore, potrebbe sostituire il percorso con un
# collegamento mentre root lo monta: in quel caso si monta la prima cartella che
# lui non può sostituire, e un eventuale scambio porta solo dentro quella.
trusted_mount() {
  local cur="" x parts
  IFS=/ read -r -a parts <<<"${1#/}"
  for x in "${parts[@]}"; do
    # cur è la cartella che contiene x: dev'essere di root e non scrivibile da altri
    if [[ -n "$cur" ]] && { [[ "$(stat -c %u -- "$cur")" != 0 ]] \
         || grep -qE '^(user:[^:]+|group:[^:]*|other:):.w' <<<"$(getfacl -cp -- "$cur")"; }; then break; fi
    cur+="/$x"
  done
  echo "$cur"
}

# Da elemento a cartella: imposta KIND, ROOT, MOUNT, i permessi dei file nuovi e,
# per i siti, SUSER
resolve() {
  local name="${1#*:}" dir st
  KIND="${1%%:*}"; SUSER=""; MOUNT=""; FMODE=640; DMODE=2750
  case "$KIND" in
    site|logs)
      valid_domain "$name" && [[ -f "$(site_meta_file "$name")" ]] || die "Sito non trovato: $name"
      dir="$(site_meta_get "$name" SITE_DIR)"; SUSER="$(site_meta_get "$name" USER)"
      [[ "$dir" == /* && -n "$SUSER" ]] && id "$SUSER" &>/dev/null || die "Dati del sito $name incompleti: rilancia add-site.sh"
      [[ "$(id -u "$SUSER")" -ne 0 ]] || die "Utente del sito non ammesso"
      if [[ $KIND == site ]]; then ROOT="$dir/httpdocs"; else ROOT="$dir/logs"; fi ;;
    docker)
      [[ "$name" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ && -f "$APPS_DIR/$name/compose.yaml" ]] || die "App non trovata: $name"
      ROOT="$APPS_DIR/$name"; FMODE=644; DMODE=755 ;;
    ftp)
      [[ "$name" =~ ^[0-9]{1,10}$ ]] && ftp_on || die "Percorso FTP non trovato"
      ROOT="$(mariadb -N -B "$FTP_DB" -e "SELECT path FROM ftp_paths WHERE id=$name")"
      [[ "$ROOT" == /* ]] || die "Percorso FTP non trovato: forse è stato tolto dall'account"
      st="$(ftp_state "$ROOT")"
      case "$st" in
        ok)      if ! in_site "$ROOT"; then DMODE=750; fi ;;   # come i file caricati via FTP
        ro)      KIND=logs ;;
        missing) die "Cartella mancante: $ROOT" ;;
        covered) die "Il percorso $ROOT contiene siti, app o parti riservate: apri i singoli elementi" ;;
        =*)      resolve "${st#=}"; return ;;
      esac
      MOUNT="$(trusted_mount "$ROOT")" ;;
    *) die "Elemento non valido: $1" ;;
  esac
  [[ -d "$ROOT" && ! -L "$ROOT" ]] || die "Cartella mancante: $ROOT"
  if [[ -z "$MOUNT" ]]; then ROOT="$(realpath -e -- "$ROOT")"; MOUNT="$ROOT"; fi
}

# Esegue lib/files-box.sh nell'ambiente isolato
box() {   # box <comando> [argomenti...]
  local c="$1" p="" x a=() run=() parts; shift
  command -v bwrap >/dev/null || die "Manca bubblewrap: rilancia panel/install-panel.sh (oppure apt install bubblewrap)"
  a=(--ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/sbin /sbin --symlink usr/lib /lib --symlink usr/lib64 /lib64
     --ro-bind-try /etc/localtime /etc/localtime --proc /proc --dev /dev --perms 1777 --tmpfs /tmp)
  # Cartelle superiori: vuote, solo per mantenere lo stesso percorso (così
  # funzionano i collegamenti assoluti interni all'elemento)
  IFS=/ read -r -a parts <<<"${MOUNT#/}"
  for x in "${parts[@]}"; do p+="/$x"; a+=(--perms 0755 --dir "$p"); done
  case "$KIND" in
    site)   a+=(--bind "$MOUNT" "$MOUNT" --cap-drop ALL --cap-add CAP_SETUID --cap-add CAP_SETGID)
            run=(setpriv --reuid "$(id -u "$SUSER")" --regid "$(getent group www-data | cut -d: -f3)" --clear-groups --no-new-privs) ;;
    logs)   a+=(--ro-bind "$MOUNT" "$MOUNT" --cap-drop ALL --cap-add CAP_DAC_READ_SEARCH) ;;
    docker|ftp)
            a+=(--bind "$MOUNT" "$MOUNT")
            if [[ $KIND == docker ]]; then a+=(--ro-bind "$ROOT/compose.yaml" "$ROOT/compose.yaml"); fi
            a+=(--cap-drop ALL --cap-add CAP_DAC_OVERRIDE --cap-add CAP_FOWNER --cap-add CAP_CHOWN --cap-add CAP_FSETID) ;;
  esac
  bwrap "${a[@]}" --unshare-net --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --new-session \
    --clearenv --setenv PATH /usr/bin:/bin --setenv LC_ALL C.UTF-8 --setenv HOME /tmp \
    --setenv FB_MAX_UPLOAD "$((MAX_UPLOAD * 1048576))" --setenv FB_MAX_ZIP "$((MAX_ZIP * 1048576))" \
    --setenv FB_MAX_EXTRACT "$((MAX_EXTRACT * 1048576))" --setenv FB_MAX_FILES "$MAX_FILES" --setenv FB_MAX_EDIT "$((MAX_EDIT * 1048576))" \
    --setenv FB_FMODE "$FMODE" --setenv FB_DMODE "$DMODE" \
    -- "${run[@]}" bash -c "$(cat "$BASE/lib/files-box.sh")" files-box "$c" "$ROOT" "$KIND" "$@"
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  help|-h|--help) usage 0 ;;
  elements)
    while IFS= read -r s; do [[ -n "$s" ]] && printf 'site:%s\t%s/httpdocs\n' "$s" "$(site_meta_get "$s" SITE_DIR)"; done < <(site_list)
    while IFS= read -r s; do [[ -n "$s" ]] && printf 'docker:%s\t%s/%s\n' "$s" "$APPS_DIR" "$s"; done < <(app_list)
    load_site_dirs
    # percorsi FTP: anche gli account che li usano e lo stato (vedi ftp_state)
    while IFS=$'\t' read -r i s u; do [[ -n "$i" ]] && printf 'ftp:%s\t%s\t%s\t%s\n' "$i" "$s" "$u" "$(ftp_state "$s")"; done < <(ftp_paths)
    exit 0 ;;
  cleanup)
    for e in $(site_list | sed 's/^/site:/') $(app_list | sed 's/^/docker:/') \
             $(while IFS=$'\t' read -r i s _; do [[ -n "$i" && "$(ftp_state "$s")" == ok ]] && echo "ftp:$i"; done < <(ftp_paths)); do
      ( trap - ERR; resolve "$e"; box cleanup ) || warn "Pulizia non riuscita: $e"
    done
    exit 0 ;;
esac

[[ $# -ge 1 ]] || usage 1
resolve "$1"; shift
want() { [[ $# -ge 3 && $1 -ge $2 && $1 -le $3 ]] || die "Argomenti errati per $cmd"; }
case "$cmd" in
  list)          want $# 1 3; set -- "$1" "${2:-5000}" "${3:-}" ;;
  dirs)          want $# 1 1 ;;
  sizes)         want $# 2 2; [[ "$2" =~ ^(all|one)$ ]] || die "Argomenti errati" ;;
  get)           want $# 2 2 ;;
  count|zip)     want $# 2 5001 ;;
  mkdir)         want $# 2 2 ;;
  rename)        want $# 3 3 ;;
  mv)            want $# 3 5002 ;;
  rm)            want $# 2 5001 ;;
  upload-start)  want $# 6 6; [[ "$5" =~ ^(skip|overwrite)$ && "$6" =~ ^(file|zip)$ ]] || die "Argomenti errati" ;;
  upload-chunk)  want $# 3 3 ;;
  upload-finish) want $# 5 5; [[ "$5" =~ ^(skip|overwrite)$ ]] || die "Argomenti errati" ;;
  extract)       want $# 4 4; [[ "$4" =~ ^(skip|overwrite)$ ]] || die "Argomenti errati" ;;
  upload-abort)  want $# 2 2 ;;
  unpack)        want $# 4 4; [[ "$4" =~ ^(skip|overwrite)$ ]] || die "Argomenti errati" ;;
  read)          want $# 2 2 ;;
  write)         want $# 4 4; [[ "$3" =~ ^([0-9a-f]{64}|force)$ ]] || die "Argomenti errati" ;;
  *) die "Comando sconosciuto: $cmd" ;;
esac
if [[ $KIND == logs && ! "$cmd" =~ ^(list|dirs|sizes|count|get|zip|read)$ ]]; then die "I log sono in sola lettura"; fi
# L'errore è già stato scritto dall'ambiente isolato
trap - ERR
rc=0; box "$cmd" "$@" || rc=$?
exit "$rc"
