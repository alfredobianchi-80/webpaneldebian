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
#
# Comandi (i percorsi sono relativi alla cartella dell'elemento, "" = radice)
#   elements                                elenco degli elementi
#   list   <elemento> <cartella> [max] [testo]   contenuto (campi separati da NUL)
#   dirs   <elemento> <cartella>            sottocartelle (separate da NUL)
#   count  <elemento> <cartella> <nomi...>  numero di file, cartelle e byte
#   get    <elemento> <cartella> <nome>     dimensione (prima riga) e contenuto
#   zip    <elemento> <cartella> <nomi...>  "zip" (prima riga) e archivio
#   mkdir  <elemento> <cartella> <nome>
#   rename <elemento> <cartella> <nome> <nuovo nome>
#   mv     <elemento> <cartella> <destinazione> <nomi...>
#   rm     <elemento> <cartella> <nomi...>
#   upload-start|upload-chunk|upload-finish|extract|upload-abort   (pannello)
#   cleanup                                 elimina i caricamenti interrotti da
#                                           più di un giorno (timer giornaliero)
#
# Ogni operazione gira in un ambiente isolato (bubblewrap) in cui esiste solo
# la cartella dell'elemento: un collegamento simbolico verso il resto del server
# non porta da nessuna parte. Nei siti si lavora come utente del sito, nei log
# in sola lettura, nelle app Docker come root con i soli privilegi sui file.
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

# Da elemento a cartella: imposta KIND, ROOT e, per i siti, SUSER
resolve() {
  local name="${1#*:}" dir
  KIND="${1%%:*}"; SUSER=""
  case "$KIND" in
    site|logs)
      valid_domain "$name" && [[ -f "$(site_meta_file "$name")" ]] || die "Sito non trovato: $name"
      dir="$(site_meta_get "$name" SITE_DIR)"; SUSER="$(site_meta_get "$name" USER)"
      [[ "$dir" == /* && -n "$SUSER" ]] && id "$SUSER" &>/dev/null || die "Dati del sito $name incompleti: rilancia add-site.sh"
      [[ "$(id -u "$SUSER")" -ne 0 ]] || die "Utente del sito non ammesso"
      if [[ $KIND == site ]]; then ROOT="$dir/httpdocs"; else ROOT="$dir/logs"; fi ;;
    docker)
      [[ "$name" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ && -f "$APPS_DIR/$name/compose.yaml" ]] || die "App non trovata: $name"
      ROOT="$APPS_DIR/$name" ;;
    *) die "Elemento non valido: $1" ;;
  esac
  [[ -d "$ROOT" && ! -L "$ROOT" ]] || die "Cartella mancante: $ROOT"
  ROOT="$(realpath -e -- "$ROOT")"
}

# Esegue lib/files-box.sh nell'ambiente isolato
box() {   # box <comando> [argomenti...]
  local c="$1" p="" x a=() run=() parts; shift
  command -v bwrap >/dev/null || die "Manca bubblewrap: rilancia panel/install-panel.sh (oppure apt install bubblewrap)"
  a=(--ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/sbin /sbin --symlink usr/lib /lib --symlink usr/lib64 /lib64
     --ro-bind-try /etc/localtime /etc/localtime --proc /proc --dev /dev --perms 1777 --tmpfs /tmp)
  # Cartelle superiori: vuote, solo per mantenere lo stesso percorso (così
  # funzionano i collegamenti assoluti interni all'elemento)
  IFS=/ read -r -a parts <<<"${ROOT#/}"
  for x in "${parts[@]}"; do p+="/$x"; a+=(--perms 0755 --dir "$p"); done
  case "$KIND" in
    site)   a+=(--bind "$ROOT" "$ROOT" --cap-drop ALL --cap-add CAP_SETUID --cap-add CAP_SETGID)
            run=(setpriv --reuid "$(id -u "$SUSER")" --regid "$(getent group www-data | cut -d: -f3)" --clear-groups --no-new-privs) ;;
    logs)   a+=(--ro-bind "$ROOT" "$ROOT" --cap-drop ALL --cap-add CAP_DAC_READ_SEARCH) ;;
    docker) a+=(--bind "$ROOT" "$ROOT" --ro-bind "$ROOT/compose.yaml" "$ROOT/compose.yaml"
               --cap-drop ALL --cap-add CAP_DAC_OVERRIDE --cap-add CAP_FOWNER --cap-add CAP_CHOWN --cap-add CAP_FSETID) ;;
  esac
  bwrap "${a[@]}" --unshare-net --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --new-session \
    --clearenv --setenv PATH /usr/bin:/bin --setenv LC_ALL C.UTF-8 --setenv HOME /tmp \
    --setenv FB_MAX_UPLOAD "$((MAX_UPLOAD * 1048576))" --setenv FB_MAX_ZIP "$((MAX_ZIP * 1048576))" \
    --setenv FB_MAX_EXTRACT "$((MAX_EXTRACT * 1048576))" --setenv FB_MAX_FILES "$MAX_FILES" \
    -- "${run[@]}" bash -c "$(cat "$BASE/lib/files-box.sh")" files-box "$c" "$ROOT" "$KIND" "$@"
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  help|-h|--help) usage 0 ;;
  elements)
    while IFS= read -r s; do [[ -n "$s" ]] && printf 'site:%s\t%s/httpdocs\n' "$s" "$(site_meta_get "$s" SITE_DIR)"; done < <(site_list)
    while IFS= read -r s; do [[ -n "$s" ]] && printf 'docker:%s\t%s/%s\n' "$s" "$APPS_DIR" "$s"; done < <(app_list)
    exit 0 ;;
  cleanup)
    for e in $(site_list | sed 's/^/site:/') $(app_list | sed 's/^/docker:/'); do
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
  *) die "Comando sconosciuto: $cmd" ;;
esac
if [[ $KIND == logs && ! "$cmd" =~ ^(list|dirs|count|get|zip)$ ]]; then die "I log sono in sola lettura"; fi
# L'errore è già stato scritto dall'ambiente isolato
trap - ERR
rc=0; box "$cmd" "$@" || rc=$?
exit "$rc"
