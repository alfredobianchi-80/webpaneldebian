#!/usr/bin/env bash
# =============================================================================
# schedule-admin.sh - Esecuzione pianificata di script dei siti e generali
# =============================================================================
# Uso: sudo ./schedule-admin.sh <comando> [argomenti]
#
#   job-list    [--tsv] [<host.dominio>]    pianificazioni, tutte o di un sito
#   job-save    [id] [--by utente]          crea o modifica; i dati arrivano da stdin, una
#                                           riga chiave=valore:
#                 scope (site|general) e site (host.dominio): solo alla creazione
#                 title, active (0|1), max (durata massima in minuti, da 1 a 1440)
#                 siti: target = file PHP dentro httpdocs, args = argomenti
#                 generali: type (shell|url), runas (server-tasks|root),
#                           target = comando o indirizzo, oppure target64 = lo stesso in
#                           base64, per i comandi su più righe
#                 sched (manual|minutes|hours|daily|weekly|monthly), every (minuti od ore),
#                 at (HH:MM), days (weekly: 1-7 separati da virgola; monthly: 1-31)
#   job-enable|job-disable <id>
#   job-run     <id>                        esegue subito
#   job-stop    <id>                        interrompe l'esecuzione in corso
#   job-del     <id>                        elimina la pianificazione e il suo registro
#   site-del    <host.dominio>              elimina tutte quelle di un sito
#
#   run-list    [--tsv] [--limit N] [<host.dominio>]
#   run-show    <id>                        output di un'esecuzione
#   status                                  in corso e attive con l'ultimo esito negativo
#
# Usati dal servizio server-schedule, avviato ogni minuto dal suo timer
#   tick                                    avvia le pianificazioni scadute
#   run-job     <id> <auto|manual>          una esecuzione, nel proprio servizio
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
SELF="$BASE/schedule-admin.sh"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
require_root
load_config
# shellcheck source=lib/when.sh
source "$BASE/lib/when.sh"
# shellcheck source=lib/schedule.sh
source "$BASE/lib/schedule.sh"

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

is_id() { [[ "${1:-}" =~ ^[1-9][0-9]{0,9}$ ]]; }
need_job() { is_id "${1:-}" && [[ -n "$(sql "SELECT id FROM jobs WHERE id=$1")" ]] || die "Pianificazione non trovata"; }
where_site() { [[ $# -eq 0 ]] && return 0; valid_domain "$1" || die "Sito non valido: $1"; printf "AND j.scope='site' AND j.site=%s" "$(q "$1")"; }

# Legge da stdin le righe chiave=valore in F[]; rifiuta le chiavi non previste
declare -A F=()
read_fields() {
  local allowed=" $* " line k max
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] || continue
    k="${line%%=*}"
    [[ "$line" == *=* && "$allowed" == *" $k "* ]] || die "Campo non previsto: $k"
    F[$k]="${line#*=}"
    case "$k" in target64) max=30000 ;; target) max=20000 ;; *) max=500 ;; esac
    [[ ${#F[$k]} -le $max && "${F[$k]}" != *[[:cntrl:]]* ]] || die "Valore non valido per $k"
  done
}

job_save() {
  local id="${1:-}" scope site type target argv="" runas title active max sched every=0 at="" days="" next=NULL e old d x
  [[ -z "$id" ]] || need_job "$id"
  read_fields scope site title type target target64 args runas active max sched every at days
  if [[ -n "$id" ]]; then IFS="$SEP" read -r scope site < <(sqls "SELECT scope, site FROM jobs WHERE id=$id")
  else scope="${F[scope]:-}"; site="${F[site]:-}"; fi
  title="${F[title]:-}"
  [[ -n "$title" && ${#title} -le 60 ]] || die "Indica un nome (al massimo 60 caratteri)"
  target="${F[target]:-}"
  if [[ -n "${F[target64]:-}" ]]; then
    target="$(base64 -d <<<"${F[target64]}" 2>/dev/null | tr -d '\000'; exit "${PIPESTATUS[0]}")" || die "Comando non valido"
    target="${target//$'\r'/}"
    [[ "${target//[$'\n\t']/}" != *[[:cntrl:]]* ]] || die "Il comando contiene caratteri non ammessi"
  fi
  [[ -n "${target//[$' \n\t']/}" ]] || die "Indica che cosa eseguire"

  case "$scope" in
    site)
      valid_domain "$site" || die "Sito non valido: $site"
      type=php; runas=""
      e="$(site_problem "$site")"; [[ -z "$e" ]] || die "$e"
      target="${target#/}"
      # Percorso relativo a httpdocs, senza uscirne
      [[ ${#target} -le 300 && "$target" =~ ^[A-Za-z0-9._@+=\ -]+(/[A-Za-z0-9._@+=\ -]+)*$ && "/$target/" != */../* && "/$target/" != */./* ]] \
        || die "Percorso del file non valido: scrivilo a partire da httpdocs, per esempio cron/invio.php"
      php_file_ok "$site" "$target" || die "Il file $target non c'è in httpdocs, non è leggibile dal sito o non è uno script PHP"
      argv="${F[args]:-}"; argv="${argv#"${argv%%[! ]*}"}"; argv="${argv%"${argv##*[! ]}"}"
      [[ "$argv" =~ ^[A-Za-z0-9._@+=:,/\ -]*$ ]] || die "Argomenti non validi: ammessi lettere, numeri, spazi e . _ @ + = : , / -" ;;
    general)
      site=""; type="${F[type]:-}"; runas="${F[runas]:-$SC_USER}"
      [[ "$runas" == "$SC_USER" || "$runas" == root ]] || die "Utente non ammesso: $runas"
      case "$type" in
        shell)
          e="$(bash -n <<<"$target" 2>&1)" || die "Errore di sintassi nel comando: ${e//bash: line/riga}" ;;
        url)
          [[ ${#target} -le 2000 && "$target" =~ ^https?://[^[:space:]/?#]+[^[:space:]]*$ && "$target" != *[[:cntrl:]]* ]] || die "Indirizzo non valido: deve iniziare con http:// o https://"
          runas="$SC_USER" ;;      # per una richiesta web non servono mai privilegi
        *) die "Tipo non valido" ;;
      esac ;;
    *) die "Indica se è di un sito o generale (scope)" ;;
  esac

  active="${F[active]:-0}"; [[ "$active" =~ ^[01]$ ]] || die "Valore non valido per active"
  max="${F[max]:-60}"
  [[ "$max" =~ ^[0-9]{1,4}$ && $((10#$max)) -ge 1 && $((10#$max)) -le 1440 ]] || die "Durata massima: da 1 a 1440 minuti"
  max=$((10#$max))
  sched="${F[sched]:-}"; every="${F[every]:-0}"; at="${F[at]:-}"
  [[ "$every" =~ ^[0-9]{1,3}$ ]] || die "Intervallo non valido"; every=$((10#$every))
  case "$sched" in
    manual)  every=0; at="" ;;
    minutes) [[ " 1 2 3 4 5 6 10 12 15 20 30 " == *" $every "* ]] || die "Minuti ammessi: 1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30"; at="" ;;
    hours)   [[ $every -ge 1 && $every -le 168 ]] || die "Indica ogni quante ore, da 1 a 168"; at="${at:-00:00}" ;;
    daily)   every=0 ;;
    weekly)  every=0
             for d in 1 2 3 4 5 6 7; do if [[ ",${F[days]:-}," == *",$d,"* ]]; then days+="${days:+,}$d"; fi; done
             [[ -n "$days" ]] || die "Scegli almeno un giorno della settimana" ;;
    monthly) every=0; x="${F[days]:-}"
             [[ "$x" =~ ^[0-9]{1,2}$ && $((10#$x)) -ge 1 && $((10#$x)) -le 31 ]] || die "Giorno del mese: da 1 a 31"
             days=$((10#$x)) ;;
    *) die "Periodicità non valida" ;;
  esac
  if [[ ! "$sched" =~ ^(manual|minutes)$ ]]; then [[ "$at" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "Ora non valida: indica HH:MM"; fi

  # Una modifica che non cambia l'orario non sposta la prossima esecuzione
  old=""
  if [[ -n "$id" ]]; then
    old="$(sql "SELECT next_run FROM jobs WHERE id=$id AND sched='$sched' AND every=$every AND at='$at' AND days='$days' AND active=1 AND next_run IS NOT NULL")"
  fi
  if [[ $active == 1 && $sched != manual ]]; then next="${old:-$(next_run "$sched" "$every" "$at" "$(date +%s)" "$days")}"; fi
  if [[ -n "$id" ]]; then
    sql "UPDATE jobs SET title=$(q "$title"), type='$type', target=$(q "$target"), args=$(q "$argv"), runas='$runas', active=$active, sched='$sched',
      every=$every, at='$at', days='$days', max_min=$max, next_run=$next WHERE id=$id"
  else
    id="$(sql "INSERT INTO jobs (scope, site, title, type, target, args, runas, active, sched, every, at, days, max_min, created_by, next_run)
      VALUES ('$scope', $(q "$site"), $(q "$title"), '$type', $(q "$target"), $(q "$argv"), '$runas', $active, '$sched', $every, '$at', '$days', $max,
      $(q "$BY"), $next); SELECT last_insert_rowid()")"
  fi
  echo "id $id"
  ok "Pianificazione «$title» salvata"
}

job_stop() {
  sql "UPDATE runs SET stopped=1 WHERE job_id=$1 AND status='running'"
  systemctl stop "$(job_unit "$1")-cmd.service" 2>/dev/null || true
}

# Tutto in una funzione: bash la legge per intero prima di eseguirla, così un
# aggiornamento che sostituisce questo file non tocca un'esecuzione in corso
main() {
local TSV=no LIMIT=500 args=()
BY=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tsv)   TSV=yes ;;
    --by)    BY="${2:-}"; shift; [[ "$BY" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || die "Utente non valido" ;;
    --limit) LIMIT="${2:-}"; shift; [[ "$LIMIT" =~ ^[0-9]{1,5}$ ]] || die "Limite non valido" ;;
    *)       args+=("$1") ;;
  esac
  shift
done
set -- "${args[@]}"
local cmd="${1:-help}" id w out; shift || true
[[ "$cmd" =~ ^(help|-h|--help)$ ]] && usage 0
db_init

case "$cmd" in
  job-list)
    [[ $# -le 1 ]] || usage 1
    w="$(where_site "$@")" || exit 1
    # id, ambito, sito, nome, tipo, cosa (esadecimale: può avere più righe), argomenti, utente, attiva, sched, ogni, alle, giorni,
    # durata massima, creata da, prossima, ultima esecuzione, ultimo esito, id ultima esecuzione
    out="SELECT j.id, j.scope, j.site, j.title, j.type, hex(j.target), j.args, j.runas, j.active, j.sched, j.every, j.at, j.days, j.max_min, j.created_by,
           CASE WHEN j.active=1 AND j.next_run IS NOT NULL THEN strftime('%Y-%m-%d %H:%M', j.next_run, 'unixepoch', 'localtime') ELSE '' END,
           COALESCE(strftime('%Y-%m-%d %H:%M', r.started, 'unixepoch', 'localtime'),''), COALESCE(r.status,''), COALESCE(r.id,'')
         FROM jobs j LEFT JOIN runs r ON r.id=(SELECT MAX(id) FROM runs WHERE job_id=j.id)
         WHERE 1 $w ORDER BY j.scope, j.site, j.title COLLATE NOCASE, j.id"
    if [[ $TSV == yes ]]; then sql "$out"; else
      sql_table "SELECT j.id, CASE j.scope WHEN 'site' THEN j.site ELSE '(generale)' END AS sito, j.title AS nome, j.type AS tipo, j.active AS attiva, j.sched,
        j.every AS ogni, j.at AS alle, j.days AS giorni, j.runas AS utente FROM jobs j WHERE 1 $w ORDER BY 2, 1"
    fi ;;

  job-save) job_save "$@" ;;

  job-enable|job-disable)
    need_job "${1:-}"
    if [[ $cmd == job-disable ]]; then sql "UPDATE jobs SET active=0, next_run=NULL WHERE id=$1"; ok "Pianificazione disattivata"
    else job_reschedule "$1"; sql "UPDATE jobs SET active=1 WHERE id=$1"; ok "Pianificazione attivata"; fi ;;

  job-run)
    need_job "${1:-}"
    if job_running "$1"; then die "È già in corso"; fi
    id="$(sql "SELECT site FROM jobs WHERE id=$1 AND scope='site'")"
    if [[ -n "$id" && "$(site_meta_get "$id" ENABLED)" == no ]]; then die "Il sito $id è sospeso: riattivalo per eseguire i suoi script"; fi
    job_start "$1" manual || die "Esecuzione non avviata"
    ok "Esecuzione avviata: l'esito comparirà nel registro" ;;

  job-stop)
    need_job "${1:-}"
    job_running "$1" || die "Non è in corso"
    job_stop "$1"
    ok "Esecuzione interrotta" ;;

  job-del)
    need_job "${1:-}"
    ask_yes_no "Eliminare la pianificazione e il suo registro?" n || exit 0
    if job_running "$1"; then die "È in corso: interrompila o attendi la fine"; fi
    sql "DELETE FROM runs WHERE job_id=$1; DELETE FROM jobs WHERE id=$1"
    ok "Pianificazione eliminata" ;;

  site-del)
    [[ $# -eq 1 ]] || usage 1
    w="$(where_site "$1")" || exit 1
    local n=0 t
    for id in $(sql "SELECT j.id FROM jobs j WHERE 1 $w"); do
      sql "UPDATE jobs SET active=0, next_run=NULL WHERE id=$id"
      if job_running "$id"; then
        job_stop "$id"
        for t in 1 2 3 4 5 6 7 8 9 10; do job_running "$id" || break; sleep 1; done
      fi
      sql "DELETE FROM runs WHERE job_id=$id; DELETE FROM jobs WHERE id=$id"; n=$((n + 1))
    done
    [[ $n -eq 0 ]] || ok "Pianificazioni del sito eliminate: $n" ;;

  # ----------------------------------------------------------- registro ----
  run-list)
    [[ $# -le 1 ]] || usage 1
    w="$(where_site "$@")" || exit 1; w="${w//j./r.}"
    # id, id pianificazione, nome, ambito, sito, avvio, inizio, durata in secondi, esito, codice, messaggio
    out="SELECT r.id, r.job_id, r.title, r.scope, r.site, r.trigger, strftime('%Y-%m-%d %H:%M:%S', r.started, 'unixepoch', 'localtime'),
           COALESCE(r.finished - r.started, ''), r.status, COALESCE(r.code, ''), r.message
         FROM runs r WHERE 1 $w ORDER BY r.id DESC LIMIT $LIMIT"
    if [[ $TSV == yes ]]; then sql "$out"; else
      sql_table "SELECT r.id, r.site AS sito, r.title AS nome, strftime('%Y-%m-%d %H:%M:%S', r.started, 'unixepoch', 'localtime') AS inizio,
        r.finished - r.started AS secondi, r.status AS esito, r.message AS messaggio FROM runs r WHERE 1 $w ORDER BY r.id DESC LIMIT $LIMIT"
    fi ;;

  run-show)
    is_id "${1:-}" || die "Esecuzione non trovata"
    sql "SELECT log FROM runs WHERE id=$1" ;;

  status)
    echo "running=$(sql "SELECT COUNT(*) FROM runs WHERE status='running'")"
    echo "failed=$(sql "SELECT COUNT(*) FROM jobs j WHERE j.active=1
      AND (SELECT status FROM runs WHERE job_id=j.id AND status<>'running' ORDER BY id DESC LIMIT 1) IN ('fail','timeout')")" ;;

  # ----------------------------------------------------------- servizio ----
  tick)
    recover
    # Un aggiornamento del pannello sta sostituendo gli script: si riprende al minuto dopo
    if systemctl is-active --quiet server-panel-job 2>/dev/null; then exit 0; fi
    tick
    if [[ "$(date +%M)" == 07 ]]; then sql "DELETE FROM runs WHERE status<>'running' AND started < strftime('%s','now') - $SC_KEEP_DAYS*86400"; fi ;;

  run-job)
    need_job "${1:-}"; [[ "${2:-}" =~ ^(auto|manual)$ ]] || usage 1
    run_job "$1" "$2" ;;

  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
exit 0
}
main "$@"
