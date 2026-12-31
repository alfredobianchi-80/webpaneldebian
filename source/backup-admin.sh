#!/usr/bin/env bash
# =============================================================================
# backup-admin.sh - Backup di siti, database, app Docker e zone DNS
# =============================================================================
# Uso: sudo ./backup-admin.sh <comando> [argomenti]
#
# Elementi: site <host.dominio> | db <database> | docker <app> | dns <zona>
#
# Destinazioni (cartella locale, FTP, FTPS)
#   dest-list   [--tsv]
#   dest-save   [id] [--by utente]       crea o modifica; i dati arrivano da stdin, una
#                                        riga chiave=valore: name, type (local|ftp|ftps|
#                                        ftpsi), host, port, user, password, path
#                                        (password vuota in modifica = resta quella salvata)
#   dest-test   <id>                     si collega, scrive, rilegge ed elimina un file.
#                                        Esce con 4 se il certificato non è attendibile e
#                                        ne stampa l'impronta ("impronta <SHA1>")
#   dest-trust  <id> <impronta>          accetta quel certificato, e solo quello
#   dest-del    <id>
#
# Backup
#   job-list    [--tsv] [<tipo> <elemento>]
#   job-save    [id] [--by utente]       crea o modifica; da stdin, chiave=valore: kind,
#                                        element (solo alla creazione), title, active (0|1),
#                                        sched (manual|hours|daily), every (ore), at (HH:MM),
#                                        dest (id), subdir, format (archive|files), keep
#                                        (0 = tutte), logs, volumes, stop, keys (0|1)
#   job-enable|job-disable <id>
#   job-run     <id>                     mette in coda ed esegue appena possibile
#   job-del     <id> [--copies]          elimina il backup; con --copies anche le copie fatte
#   element     <tipo> <elemento> [on|off]   sospende o riattiva tutti i backup dell'elemento
#
# Registro
#   run-list    [--tsv] [--limit N] [<tipo> <elemento>]
#   run-show    <id>                     dettagli di un'esecuzione
#   status                               backup in corso e backup attivi con l'ultima
#                                        esecuzione non riuscita
#   busy                                 esce con 0 se un backup è in corso
#
# Usati dal servizio server-backup, avviato ogni minuto dal suo timer
#   worker                               accoda i backup scaduti ed esegue la coda
#   recover                              chiude le esecuzioni interrotte e riavvia i
#                                        container rimasti fermi
#
# Ripristino: vedi README.md, sezione «Backup».
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
SELF="$BASE/backup-admin.sh"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
require_root
load_config
# shellcheck source=lib/when.sh
source "$BASE/lib/when.sh"
# shellcheck source=lib/backup.sh
source "$BASE/lib/backup.sh"

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

is_id() { [[ "${1:-}" =~ ^[1-9][0-9]{0,9}$ ]]; }
need_job()  { is_id "${1:-}" && [[ -n "$(sql "SELECT id FROM jobs WHERE id=$1")" ]] || die "Backup non trovato"; }
need_dest() { is_id "${1:-}" && [[ -n "$(sql "SELECT id FROM dests WHERE id=$1")" ]] || die "Destinazione non trovata"; }
valid_element() {   # valid_element <tipo> <nome>: solo la forma del nome
  case "$1" in
    site|dns) valid_domain "$2" ;;
    db)       [[ "$2" =~ ^[a-z0-9_]{1,64}$ ]] ;;
    docker)   [[ "$2" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]] ;;
    *) false ;;
  esac || die "Elemento non valido: $1 $2"
}
where_element() { [[ $# -eq 0 ]] && return 0; valid_element "$1" "$2"; printf "AND j.kind=%s AND j.name=%s" "$(q "$1")" "$(q "$2")"; }

# Legge da stdin le righe chiave=valore in F[]; rifiuta le chiavi non previste
declare -A F=()
read_fields() {
  local allowed=" $* " line k
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] || continue
    k="${line%%=*}"
    [[ "$line" == *=* && "$allowed" == *" $k "* ]] || die "Campo non previsto: $k"
    F[$k]="${line#*=}"
    [[ ${#F[$k]} -le 500 && "${F[$k]}" != *[[:cntrl:]]* ]] || die "Valore non valido per $k"
  done
}
flag() { [[ "${F[$1]:-0}" =~ ^[01]$ ]] || die "Valore non valido per $1"; echo "${F[$1]:-0}"; }

# Tutto in una funzione: bash la legge per intero prima di eseguirla, così un
# aggiornamento che sostituisce questo file non tocca un'esecuzione in corso
main() {
local TSV=no BY="" LIMIT=500 args=()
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
local cmd="${1:-help}" id type host port path w kind name out rc fp old; shift || true
[[ "$cmd" =~ ^(help|-h|--help)$ ]] && usage 0
db_init

case "$cmd" in
  # ------------------------------------------------------- destinazioni ----
  dest-list)
    # id, nome, tipo, server, porta, utente, percorso, certificato accettato, numero di backup, password presente
    out="SELECT id, name, type, host, port, user, path, fingerprint, (SELECT COUNT(*) FROM jobs j WHERE j.dest_id=d.id), password<>''
         FROM dests d ORDER BY name COLLATE NOCASE"
    if [[ $TSV == yes ]]; then sql "$out"; else sql_table "$out"; fi ;;

  dest-save)
    id="${1:-}"; [[ -z "$id" ]] || need_dest "$id"
    read_fields name type host port user password path
    name="${F[name]:-}"; type="${F[type]:-}"; host="${F[host]:-}"; port="${F[port]:-}"; path="${F[path]:-}"
    [[ -n "$name" && ${#name} -le 60 ]] || die "Indica un nome (al massimo 60 caratteri)"
    [[ -z "$(sql "SELECT id FROM dests WHERE name=$(q "$name") COLLATE NOCASE AND id<>${id:-0}")" ]] || die "Esiste già una destinazione di nome $name"
    valid_path "$path"
    local mount=""
    fp=""
    case "$type" in
      local)
        host=""; port=0; F[user]=""; F[password]=""
        path="$(local_path "$path")" || exit 1
        # Se il disco non è montato la copia finirebbe sul disco di sistema: lo ricordo per controllarlo
        mount="$(findmnt -no TARGET --target "$(_existing "$path")")" ;;
      ftp|ftps|ftpsi)
        [[ "$host" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ || "$host" =~ ^[0-9a-fA-F:]{2,39}$ ]] || die "Server non valido: $host"
        if [[ -z "$port" ]]; then if [[ $type == ftpsi ]]; then port=990; else port=21; fi; fi
        [[ "$port" =~ ^[0-9]{1,5}$ && $port -ge 1 && $port -le 65535 ]] || die "Porta non valida: $port"
        [[ "${F[user]:-}" =~ ^[^[:space:],\"\'\\]{1,128}$ ]] || die "Utente non valido: senza spazi, virgole, virgolette e barre rovesciate"
        if [[ -n "$id" ]]; then
          IFS="$SEP" read -r old w out < <(sqls "SELECT host||':'||port, fingerprint, password FROM dests WHERE id=$id")
          # La password salvata non va mai inviata a un server diverso da quello per cui è stata scritta
          if [[ -z "${F[password]:-}" ]]; then
            [[ "$old" == "$host:$port" ]] || die "Il server è cambiato: scrivi di nuovo la password"
            F[password]="$out"
          fi
          if [[ "$old" == "$host:$port" ]]; then fp="$w"; fi
        fi
        [[ -n "${F[password]:-}" ]] || die "Indica la password" ;;
      *) die "Tipo di destinazione non valido: $type" ;;
    esac
    if [[ -n "$id" ]]; then
      # Le copie già fatte restano dove sono: se cambia il posto non vanno più cercate lì
      sql "UPDATE runs SET copy=0 WHERE dest_id=$id AND EXISTS (SELECT 1 FROM dests d WHERE d.id=$id AND
             ((d.type='local')<>('$type'='local') OR d.host<>$(q "$host") OR d.user<>$(q "${F[user]}")));
           UPDATE dests SET name=$(q "$name"), type='$type', host=$(q "$host"), port=$port, user=$(q "${F[user]}"),
             password=$(q "${F[password]}"), path=$(q "$path"), fingerprint=$(q "$fp"), mount=$(q "$mount") WHERE id=$id"
    else
      id="$(sql "INSERT INTO dests (name, type, host, port, user, password, path, fingerprint, mount, created_by) VALUES ($(q "$name"), '$type',
        $(q "$host"), $port, $(q "${F[user]}"), $(q "${F[password]}"), $(q "$path"), '', $(q "$mount"), $(q "$BY")); SELECT last_insert_rowid()")"
    fi
    echo "id $id"
    ok "Destinazione $name salvata" ;;

  dest-test)
    need_dest "${1:-}"; dest_load "$1"
    rc=0; dest_test || rc=$?
    exit "$rc" ;;

  dest-trust)
    need_dest "${1:-}"
    [[ "${2:-}" =~ ^([0-9A-F]{2}:){19}[0-9A-F]{2}$ ]] || die "Impronta non valida"
    sql "UPDATE dests SET fingerprint='$2' WHERE id=$1 AND type IN ('ftps','ftpsi')"
    ok "Certificato accettato: $2" ;;

  dest-del)
    need_dest "${1:-}"
    [[ "$(sql "SELECT COUNT(*) FROM jobs WHERE dest_id=$1")" == 0 ]] || die "La destinazione è usata da uno o più backup: cambiali prima di eliminarla"
    ask_yes_no "Eliminare la destinazione? Le copie già fatte restano." n || exit 0
    sql "UPDATE runs SET copy=0 WHERE dest_id=$1; DELETE FROM dests WHERE id=$1"
    ok "Destinazione eliminata (le copie già fatte restano)" ;;

  # ------------------------------------------------------------- backup ----
  job-list)
    [[ $# -eq 0 || $# -eq 2 ]] || usage 1
    w="$(where_element "$@")" || exit 1
    # id, tipo, elemento, nome, attivo, elemento attivo, sched, ogni, alle, id destinazione, destinazione, tipo destinazione,
    # sottocartella, formato, copie, log, volumi, arresto, chiavi, creato da, prossima, in coda, ultima esecuzione, ultimo esito, ultima dimensione
    out="SELECT j.id, j.kind, j.name, j.title, j.active, COALESCE(e.enabled,1), j.sched, j.every, j.at, j.dest_id, d.name, d.type,
           j.subdir, j.format, j.keep, j.opt_logs, j.opt_volumes, j.opt_stop, j.opt_keys, j.created_by,
           CASE WHEN j.active=1 AND COALESCE(e.enabled,1)=1 AND j.next_run IS NOT NULL THEN strftime('%Y-%m-%d %H:%M', j.next_run, 'unixepoch', 'localtime') ELSE '' END,
           j.queued, COALESCE(strftime('%Y-%m-%d %H:%M', r.started, 'unixepoch', 'localtime'),''), COALESCE(r.status,''), COALESCE(r.bytes,'')
         FROM jobs j JOIN dests d ON d.id=j.dest_id LEFT JOIN elements e ON e.kind=j.kind AND e.name=j.name
         LEFT JOIN runs r ON r.id=(SELECT MAX(id) FROM runs WHERE job_id=j.id)
         WHERE 1 $w ORDER BY j.kind, j.name, j.title COLLATE NOCASE"
    if [[ $TSV == yes ]]; then sql "$out"; else
      sql_table "SELECT j.id, j.kind AS tipo, j.name AS elemento, j.title AS nome, j.active AS attivo, j.sched, j.every AS ogni, j.at AS alle,
        d.name AS destinazione, j.format AS formato, j.keep AS copie FROM jobs j JOIN dests d ON d.id=j.dest_id WHERE 1 $w ORDER BY 2,3,1"
    fi ;;

  job-save)
    id="${1:-}"; [[ -z "$id" ]] || need_job "$id"
    read_fields kind element title active sched every at dest subdir format keep logs volumes stop keys
    if [[ -n "$id" ]]; then
      IFS="$SEP" read -r kind name < <(sqls "SELECT kind, name FROM jobs WHERE id=$id")
    else
      kind="${F[kind]:-}"; name="${F[element]:-}"
      valid_element "$kind" "$name"
      rc=0; element_exists "$kind" "$name" || rc=$?
      [[ $rc -eq 0 ]] || die "$(kind_label "$kind") $name non esiste"
    fi
    [[ -n "${F[title]:-}" && ${#F[title]} -le 60 ]] || die "Indica un nome per il backup (al massimo 60 caratteri)"
    need_dest "${F[dest]:-}"
    [[ "${F[format]:-}" =~ ^(archive|files)$ ]] || die "Formato non valido"
    [[ "${F[keep]:-}" =~ ^[0-9]{1,4}$ ]] || die "Copie da conservare: indica un numero da 0 (tutte) a 9999"
    F[subdir]="${F[subdir]:-}"; valid_path "${F[subdir]}"; F[subdir]="${F[subdir]#/}"; F[subdir]="${F[subdir]%/}"
    local every=0 at="" active logs volumes stop keys next=NULL
    active="$(flag active)"; logs="$(flag logs)"; volumes="$(flag volumes)"; stop="$(flag stop)"; keys="$(flag keys)"
    case "${F[sched]:-}" in
      manual) ;;
      hours)  every="${F[every]:-}"; [[ "$every" =~ ^[0-9]{1,3}$ && $((10#$every)) -ge 1 && $((10#$every)) -le 168 ]] || die "Indica ogni quante ore, da 1 a 168"
              every=$((10#$every)); at="${F[at]:-00:00}" ;;
      daily)  at="${F[at]:-}" ;;
      *) die "Periodicità non valida" ;;
    esac
    if [[ -n "$at" ]] && ! [[ "$at" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then die "Ora non valida: $at (HH:MM)"; fi
    if [[ "${F[sched]}" == daily && -z "$at" ]]; then die "Indica l'ora"; fi
    # Una modifica che non cambia l'orario non sposta la prossima esecuzione
    if [[ -n "$id" ]]; then
      old="$(sql "SELECT CASE WHEN sched=$(q "${F[sched]}") AND every=$every AND at=$(q "$at") AND active=1 AND next_run IS NOT NULL THEN next_run ELSE '' END FROM jobs WHERE id=$id")"
    else old=""; fi
    if [[ -n "$old" ]]; then next="$old"
    elif [[ "${F[sched]}" != manual && $active == 1 ]]; then next="$(next_run "${F[sched]}" "$every" "$at" "$(date +%s)")"; fi
    if [[ -n "$id" ]]; then
      sql "UPDATE jobs SET title=$(q "${F[title]}"), active=$active, sched='${F[sched]}', every=$every, at='$at', dest_id=${F[dest]},
        subdir=$(q "${F[subdir]}"), format='${F[format]}', keep=$((10#${F[keep]})), opt_logs=$logs, opt_volumes=$volumes, opt_stop=$stop,
        opt_keys=$keys, next_run=$next WHERE id=$id"
    else
      id="$(sql "INSERT INTO jobs (kind, name, title, active, sched, every, at, dest_id, subdir, format, keep, opt_logs, opt_volumes, opt_stop, opt_keys, created_by, next_run)
        VALUES ('$kind', $(q "$name"), $(q "${F[title]}"), $active, '${F[sched]}', $every, '$at', ${F[dest]}, $(q "${F[subdir]}"), '${F[format]}',
        $((10#${F[keep]})), $logs, $volumes, $stop, $keys, $(q "$BY"), $next); SELECT last_insert_rowid()")"
    fi
    echo "id $id"
    ok "Backup «${F[title]}» salvato" ;;

  job-enable|job-disable)
    need_job "${1:-}"
    if [[ $cmd == job-disable ]]; then
      sql "UPDATE jobs SET active=0, next_run=NULL, queued=CASE WHEN queued='auto' THEN '' ELSE queued END WHERE id=$1"; ok "Backup disattivato"
    else
      job_reschedule "$1"; sql "UPDATE jobs SET active=1 WHERE id=$1"; ok "Backup attivato"
    fi ;;

  job-run)
    need_job "${1:-}"
    [[ -z "$(sql "SELECT id FROM runs WHERE job_id=$1 AND status='running'")" ]] || die "Questo backup è già in corso"
    sql "UPDATE jobs SET queued='manual', queued_at=CAST(strftime('%s','now') AS INTEGER) WHERE id=$1"
    systemctl start --no-block server-backup.service 2>/dev/null || warn "Servizio server-backup non disponibile: rilancia panel/install-panel.sh"
    ok "Backup in coda: l'esito comparirà nel registro" ;;

  job-del)
    need_job "${1:-}"
    [[ -z "${2:-}" || "$2" == --copies ]] || die "Opzione non ammessa: $2"
    [[ -z "$(sql "SELECT id FROM runs WHERE job_id=$1 AND status='running'")" ]] || die "Il backup è in corso: riprova quando è finito"
    ask_yes_no "Eliminare il backup${2:+ e tutte le sue copie}?" n || exit 0
    if [[ "${2:-}" == --copies ]]; then
      copies_prune "$1" 0 all
      [[ -z "$PRUNE_ERR" ]] || die "Alcune copie non sono state eliminate, il backup resta: $PRUNE_ERR"
    fi
    sql "UPDATE runs SET copy=0 WHERE job_id=$1; DELETE FROM jobs WHERE id=$1"
    if [[ "${2:-}" == --copies ]]; then ok "Backup e copie eliminati"; else ok "Backup eliminato (le copie già fatte restano)"; fi ;;

  element)
    [[ $# -ge 2 && $# -le 3 ]] || usage 1
    valid_element "$1" "$2"
    if [[ $# -eq 2 ]]; then
      out="$(sql "SELECT enabled FROM elements WHERE kind='$1' AND name=$(q "$2")")"; if [[ "${out:-1}" == 1 ]]; then echo on; else echo off; fi
      exit 0
    fi
    [[ "$3" =~ ^(on|off)$ ]] || usage 1
    sql "INSERT OR REPLACE INTO elements (kind, name, enabled) VALUES ('$1', $(q "$2"), $([[ $3 == on ]] && echo 1 || echo 0))"
    if [[ $3 == on ]]; then
      # Gli orari passati durante la sospensione non vanno recuperati
      for id in $(sql "SELECT id FROM jobs WHERE kind='$1' AND name=$(q "$2") AND active=1"); do job_reschedule "$id"; done
      ok "Backup di $2 attivi"
    else
      sql "UPDATE jobs SET queued='' WHERE kind='$1' AND name=$(q "$2") AND queued='auto'"
      ok "Backup di $2 sospesi"
    fi ;;

  # ----------------------------------------------------------- registro ----
  run-list)
    [[ $# -eq 0 || $# -eq 2 ]] || usage 1
    w="$(where_element "$@")" || exit 1; w="${w//j./r.}"
    # id, id backup, nome, tipo, elemento, avvio (auto|manual), inizio, durata in secondi, byte, esito, messaggio, destinazione, copia, copia presente
    out="SELECT r.id, r.job_id, r.title, r.kind, r.name, r.trigger, strftime('%Y-%m-%d %H:%M:%S', r.started, 'unixepoch', 'localtime'),
           COALESCE(r.finished - r.started, ''), COALESCE(r.bytes, ''), r.status, r.message, r.dest, r.target, r.copy
         FROM runs r WHERE 1 $w ORDER BY r.id DESC LIMIT $LIMIT"
    if [[ $TSV == yes ]]; then sql "$out"; else
      sql_table "SELECT r.id, r.kind AS tipo, r.name AS elemento, r.title AS nome, strftime('%Y-%m-%d %H:%M', r.started, 'unixepoch', 'localtime') AS inizio,
        r.bytes AS byte, r.status AS esito, r.message AS messaggio FROM runs r WHERE 1 $w ORDER BY r.id DESC LIMIT $LIMIT"
    fi ;;

  run-show)
    is_id "${1:-}" || die "Esecuzione non trovata"
    out="$(sql "SELECT log FROM runs WHERE id=$1")"; echo "${out:-(nessun dettaglio)}" ;;

  status)
    echo "running=$(sql "SELECT COUNT(*) FROM runs WHERE status='running'")"
    echo "queued=$(sql "SELECT COUNT(*) FROM jobs WHERE queued<>''")"
    echo "failed=$(sql "SELECT COUNT(*) FROM jobs j LEFT JOIN elements e ON e.kind=j.kind AND e.name=j.name WHERE j.active=1 AND COALESCE(e.enabled,1)=1
      AND (SELECT status FROM runs WHERE job_id=j.id AND status<>'running' ORDER BY id DESC LIMIT 1) IN ('fail','aborted')")" ;;

  busy) worker_busy || exit 1 ;;

  # ----------------------------------------------------------- servizio ----
  worker)
    exec 9>"$BK_LOCK"
    flock -n 9 || exit 0
    recover
    while :; do
      # Un aggiornamento del pannello può sostituire gli script e riavviare MariaDB
      if systemctl is-active --quiet server-panel-job 2>/dev/null; then exit 0; fi
      enqueue_due
      id="$(sql "SELECT id FROM jobs WHERE queued<>'' ORDER BY queued_at, id LIMIT 1")"
      [[ -n "$id" ]] || break
      local trigger; trigger="$(sql "SELECT queued FROM jobs WHERE id=$id; UPDATE jobs SET queued='' WHERE id=$id")"
      # Processo a parte: un errore grave o il tempo scaduto fermano solo questo backup
      timeout --kill-after=60 "$((BK_MAX_HOURS * 3600))" bash "$SELF" run-job "$id" "$trigger" 9>&- || true
      recover
    done
    sql "DELETE FROM runs WHERE copy=0 AND status<>'running' AND started < strftime('%s','now') - 365*86400" ;;

  run-job)
    need_job "${1:-}"; [[ "${2:-}" =~ ^(auto|manual)$ ]] || usage 1
    run_job "$1" "$2" ;;

  recover)
    exec 9>"$BK_LOCK"
    flock -n 9 || exit 0
    recover ;;

  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
exit 0
}
main "$@"
