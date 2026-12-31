# shellcheck shell=bash
# =============================================================================
# lib/schedule.sh - Funzioni di schedule-admin.sh
# =============================================================================
# Impostazioni e registro stanno in un database SQLite leggibile solo da root: comandi,
# indirizzi e output possono contenere password.
# =============================================================================

SC_DIR=/var/lib/server-schedule
SC_DB="$SC_DIR/schedule.sqlite"
SC_RUN=/run/server-schedule            # un file di comandi per ogni esecuzione in corso
SC_USER=server-tasks                   # utente senza privilegi degli script generali
SC_KEEP_RUNS=200                       # esecuzioni conservate per ogni pianificazione
SC_KEEP_DAYS=90                        # ... e per quanti giorni
SC_LOG_BYTES=32768                     # output conservato: inizio e fine, tanto ciascuno
SEP=$'\x1f'

# ---------- Database ---------------------------------------------------------
q() { printf "'%s'" "${1//\'/\'\'}"; }
# Le istruzioni passano da stdin: possono contenere password, che negli argomenti sarebbero visibili
_sqlite() { sqlite3 -batch -bail -noheader -cmd '.timeout 20000' "$@" "$SC_DB"; }
sql()  { _sqlite -separator $'\t' <<<"$1"; }
sqls() { _sqlite -separator "$SEP" <<<"$1"; }
sql_table() { sqlite3 -batch -bail -header -column -cmd '.timeout 20000' "$SC_DB" <<<"$1"; }

db_init() {
  command -v sqlite3 >/dev/null || die "Manca sqlite3: rilancia panel/install-panel.sh (oppure apt install sqlite3)"
  [[ -d "$SC_DIR" ]] || install -d -m 700 "$SC_DIR"
  if [[ ! -s "$SC_DB" ]]; then (umask 077; : >>"$SC_DB"); fi
  if [[ "$(sql 'PRAGMA user_version')" -lt 1 ]]; then
    # scope: site (file PHP di un sito) | general; type: php | shell | url
    sql "BEGIN IMMEDIATE;
      CREATE TABLE IF NOT EXISTS jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, scope TEXT NOT NULL, site TEXT NOT NULL DEFAULT '', title TEXT NOT NULL,
        type TEXT NOT NULL, target TEXT NOT NULL, args TEXT NOT NULL DEFAULT '', runas TEXT NOT NULL, active INTEGER NOT NULL,
        sched TEXT NOT NULL, every INTEGER NOT NULL DEFAULT 0, at TEXT NOT NULL DEFAULT '', days TEXT NOT NULL DEFAULT '',
        max_min INTEGER NOT NULL, created_by TEXT NOT NULL DEFAULT '', next_run INTEGER);
      CREATE TABLE IF NOT EXISTS runs (id INTEGER PRIMARY KEY AUTOINCREMENT, job_id INTEGER NOT NULL, title TEXT NOT NULL, scope TEXT NOT NULL,
        site TEXT NOT NULL, trigger TEXT NOT NULL, started INTEGER NOT NULL, finished INTEGER, status TEXT NOT NULL, code INTEGER,
        message TEXT NOT NULL DEFAULT '', log TEXT NOT NULL DEFAULT '', skipped INTEGER NOT NULL DEFAULT 0, stopped INTEGER NOT NULL DEFAULT 0);
      CREATE INDEX IF NOT EXISTS runs_job ON runs (job_id, id);
      PRAGMA user_version=1; COMMIT;"
  fi
}

# ---------- Siti -------------------------------------------------------------
# Motivo per cui gli script del sito non si possono eseguire (vuoto = si può)
site_problem() {
  local php
  [[ -f "$(site_meta_file "$1")" ]] || { echo "Il sito $1 non esiste più"; return; }
  php="$(site_meta_get "$1" PHP)"
  if [[ ! "$php" =~ ^[0-9]\.[0-9]+$ ]]; then echo "Il sito $1 non usa PHP"
  elif [[ ! -x "/usr/bin/php$php" ]]; then echo "Manca PHP $php da riga di comando: installa il pacchetto php$php-cli"
  elif ! id "$(site_owner "$1")" &>/dev/null; then echo "Manca l'utente di sistema del sito $1"; fi
}
site_dir()   { site_meta_get "$1" SITE_DIR; }
# Utente con cui gira il PHP del sito: quello del dominio, anche per gli altri host
site_owner() { site_user "$(site_meta_get "$1" DOMAIN)"; }

# Opzioni di PHP uguali a quelle del sito: da riga di comando il pool non vale, quindi
# cartelle permesse e funzioni disattivate vanno ripetute. Un argomento per riga
site_php_opts() {
  local fqdn="$1" php pool k v
  php="$(site_meta_get "$fqdn" PHP)"; pool="/etc/php/$php/fpm/pool.d/$fqdn.conf"
  printf -- '-c\n/etc/php/%s/fpm/php.ini\n' "$php"
  while IFS=$'\t' read -r k v; do
    [[ "$k" == error_log ]] || printf -- '-d\n%s="%s"\n' "$k" "$v"
  done < <(sed -nE 's/^php_admin_value\[([a-z_.]+)\][[:space:]]*=[[:space:]]*([^"]*)$/\1\t\2/p' "$pool")
  # Gli errori vanno nel registro della schedulazione, non in php_error.log. La durata la limita il servizio
  printf -- '-d\n%s\n' display_errors=stderr log_errors=0 html_errors=0 max_execution_time=0
}

# ---------- Orari ------------------------------------------------------------
job_reschedule() {
  local s e a d n=NULL
  IFS="$SEP" read -r s e a d < <(sqls "SELECT sched, every, at, days FROM jobs WHERE id=$1")
  if [[ $s != manual ]]; then n="$(next_run "$s" "$e" "$a" "$(date +%s)" "$d")"; fi
  sql "UPDATE jobs SET next_run=$n WHERE id=$1"
}
job_unit() { echo "server-sched-$1"; }
job_running() { systemctl is-active --quiet "$(job_unit "$1")" 2>/dev/null; }

# job_start <id> <auto|manual>: esecuzione in un servizio proprio, così uno script lento
# non ferma gli altri. Il nome del servizio impedisce due esecuzioni insieme
job_start() {
  systemd-run --quiet --collect --unit="$(job_unit "$1")" --description="Server Panel: schedulazione $1" \
    -p KillMode=mixed -p TimeoutStopSec=40 -p StandardOutput=null -p Nice=5 \
    /bin/bash "$SELF" run-job "$1" "$2"
}

# Avvia quelle scadute. Un orario saltato (server spento) si recupera una volta sola
tick() {
  local now id s e a d scope site; now="$(date +%s)"
  while IFS="$SEP" read -r id s e a d scope site; do
    [[ -n "$id" ]] || continue
    sql "UPDATE jobs SET next_run=$(next_run "$s" "$e" "$a" "$now" "$d") WHERE id=$id"
    # Sito sospeso: gli orari passano senza eseguire nulla
    if [[ $scope == site && -f "$(site_meta_file "$site")" && "$(site_meta_get "$site" ENABLED)" == no ]]; then continue; fi
    if job_running "$id"; then
      sql "UPDATE runs SET skipped=skipped+1 WHERE job_id=$id AND status='running'"
    else job_start "$id" auto || warn "Schedulazione $id non avviata"; fi
  done < <(sqls "SELECT id, sched, every, at, days, scope, site FROM jobs WHERE active=1 AND sched<>'manual' AND next_run IS NOT NULL AND next_run<=$now")
}

# Chiude le esecuzioni rimaste «in corso» senza più un servizio (server riavviato)
recover() {
  local id job
  while IFS="$SEP" read -r id job; do
    if [[ -z "$id" ]] || job_running "$job"; then continue; fi
    # Ricontrollo lo stato nella stessa istruzione: nel frattempo può essersi chiusa da sola
    sql "UPDATE runs SET status='aborted', finished=CAST(strftime('%s','now') AS INTEGER),
           message='Interrotto: server riavviato o servizio fermato' WHERE id=$id AND status='running'"
  done < <(sqls "SELECT id, job_id FROM runs WHERE status='running'")
}

# ---------- Esecuzione -------------------------------------------------------
# File bash con ciò che va eseguito: così nessun carattere viene interpretato da systemd
write_command() {   # write_command <file>; usa le variabili J_*
  local file="$1" x args=()
  {
    echo '#!/bin/bash'
    echo 'export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8'
    case "$J_TYPE" in
      php)
        # Stessi parametri ed estensioni del PHP del sito (Sistema > Apache > Parametri PHP), non quelli da riga di comando
        echo "export PHP_INI_SCAN_DIR=/etc/php/$(site_meta_get "$J_SITE" PHP)/fpm/conf.d"
        mapfile -t args < <(site_php_opts "$J_SITE")
        # -- prima degli argomenti: non possono cambiare le opzioni di PHP
        args=("/usr/bin/php$(site_meta_get "$J_SITE" PHP)" "${args[@]}" -f "$(site_dir "$J_SITE")/httpdocs/$J_TARGET" --)
        # shellcheck disable=SC2206
        set -f; args+=($J_ARGS); set +f
        printf 'exec'; printf ' %q' "${args[@]}"; echo ;;
      url)
        # Con un errore HTTP (400 e oltre) l'esecuzione non è riuscita, ma la risposta resta nel registro
        printf 'exec curl --silent --show-error --fail-with-body --location --proto =http,https --proto-redir =http,https --globoff --max-time %s --url %q\n' "$((J_MAX * 60))" "$J_TARGET" ;;
      shell) printf '%s\n' "$J_TARGET" ;;
    esac
  } >"$file"
}

run_job() {
  local id="$1" trigger="$2" user group cwd e start rc=0 status msg log cut="" skipped stopped tries
  trap - ERR; set +e; umask 077
  local J_SCOPE J_SITE J_TITLE J_TYPE J_TARGET J_ARGS J_RUNAS J_MAX
  IFS="$SEP" read -r J_SCOPE J_SITE J_TITLE J_TYPE J_ARGS J_RUNAS J_MAX \
    < <(sqls "SELECT scope, site, title, type, args, runas, max_min FROM jobs WHERE id=$id")
  J_TARGET="$(sql "SELECT target FROM jobs WHERE id=$id")"       # può avere più righe
  RUN="$(sql "INSERT INTO runs (job_id, title, scope, site, trigger, started, status) VALUES ($id, $(q "$J_TITLE"), '$J_SCOPE', $(q "$J_SITE"),
    '$trigger', CAST(strftime('%s','now') AS INTEGER), 'running'); SELECT last_insert_rowid()")"
  [[ -n "$RUN" ]] || exit 1
  install -d -m 711 "$SC_RUN"; WORK="$(mktemp -d "$SC_RUN/run.XXXXXX")"
  trap 'rm -rf --one-file-system "${WORK:?}"' EXIT
  TERMED=no; trap 'TERMED=yes' TERM INT HUP          # fermandosi il comando, l'esecuzione viene comunque chiusa qui sotto

  e=""
  if [[ $J_SCOPE == site ]]; then
    e="$(site_problem "$J_SITE")"
    if [[ -z "$e" && ! -f "/etc/php/$(site_meta_get "$J_SITE" PHP)/fpm/pool.d/$J_SITE.conf" ]]; then e="Manca la configurazione PHP del sito: rilancia add-site.sh"; fi
    user="$(site_owner "$J_SITE")"; cwd="$(site_dir "$J_SITE")/httpdocs/$J_TARGET"; cwd="${cwd%/*}"
    if [[ -z "$e" ]] && ! php_file_ok "$J_SITE" "$J_TARGET"; then e="Il file $J_TARGET non esiste più in httpdocs o non è leggibile"; fi
  else
    user="$J_RUNAS"
    if [[ $user == root ]]; then cwd=/root; else cwd="/var/lib/$SC_USER"; fi
    id "$user" &>/dev/null || e="Manca l'utente $user: rilancia panel/install-panel.sh"
  fi
  if [[ -n "$e" ]]; then
    sql "UPDATE runs SET status='fail', finished=CAST(strftime('%s','now') AS INTEGER), message=$(q "$e") WHERE id=$RUN"
    exit 1
  fi

  group="$(id -gn "$user")"
  write_command "$WORK/comando"
  chgrp "$group" "$WORK" "$WORK/comando"; chmod 750 "$WORK"; chmod 640 "$WORK/comando"
  start="$(date +%s)"
  # Servizio separato: alla fine o allo scadere del tempo si chiudono anche i processi rimasti
  # in background. BindsTo: si ferma se si ferma questo
  systemd-run --quiet --collect --wait --pipe --unit="$(job_unit "$id")-cmd" --description="Server Panel: comando della schedulazione $id" \
    --uid="$user" --gid="$group" --working-directory="$cwd" -p BindsTo="$(job_unit "$id").service" \
    -p RuntimeMaxSec="$((J_MAX * 60))" -p TimeoutStopSec=15 -p UMask=0022 -p Nice=5 \
    $([[ $user == root ]] || echo "-p NoNewPrivileges=yes") \
    /bin/bash "$WORK/comando" </dev/null 2>&1 \
    | { head -c "$SC_LOG_BYTES" >"$WORK/inizio"; tail -c "$SC_LOG_BYTES" >"$WORK/fine"; }
  rc="${PIPESTATUS[0]}"

  IFS="$SEP" read -r skipped stopped < <(sqls "SELECT skipped, stopped FROM runs WHERE id=$RUN")
  msg=""
  if [[ $stopped == 1 ]]; then status=aborted; msg="Interrotto dal pannello"; rc=""
  elif [[ $TERMED == yes ]]; then status=aborted; msg="Interrotto: servizio fermato"; rc=""
  elif [[ $(($(date +%s) - start)) -ge $((J_MAX * 60)) && $rc -ne 0 ]]; then status=timeout; msg="Fermato: superata la durata massima di $J_MAX $([[ $J_MAX -eq 1 ]] && echo minuto || echo minuti)"; rc=""
  elif [[ $rc -eq 0 ]]; then status=ok
  else
    status=fail; msg="Terminato con codice $rc"
    if [[ $J_TYPE == url ]]; then
      case $rc in 22) msg="L'indirizzo ha risposto con un errore HTTP" ;; 6) msg="Nome del server non trovato" ;; 7) msg="Collegamento rifiutato" ;; esac
    fi
  fi
  case "${skipped:-0}" in
    0) ;;
    1) msg+="${msg:+; }1 esecuzione saltata perché questa era ancora in corso" ;;
    *) msg+="${msg:+; }$skipped esecuzioni saltate perché questa era ancora in corso" ;;
  esac
  if [[ "$(stat -c %s "$WORK/fine")" -ge $SC_LOG_BYTES ]]; then cut=$'\n[... parte centrale non conservata ...]\n'; fi
  log="$({ cat "$WORK/inizio"; printf '%s' "$cut"; cat "$WORK/fine"; } | iconv -c -f UTF-8 -t UTF-8 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | tr -d '\000-\010\013-\037')"
  # Il registro di un'esecuzione va chiuso anche se il database è occupato
  for tries in 1 2 3; do
    sql "UPDATE runs SET status='$status', finished=CAST(strftime('%s','now') AS INTEGER), code=${rc:-NULL}, message=$(q "$msg"), log=$(q "$log") WHERE id=$RUN;
         DELETE FROM runs WHERE job_id=$id AND status<>'running' AND id<=COALESCE((SELECT id FROM runs WHERE job_id=$id ORDER BY id DESC LIMIT 1 OFFSET $SC_KEEP_RUNS), 0)" && break
    sleep "$tries"
  done
  [[ $status == ok ]] || exit 1
  exit 0
}

# Il file è dentro httpdocs, leggibile dal sito ed è PHP? Letto con l'utente del sito, non da root
php_file_ok() {   # php_file_ok <fqdn> <percorso relativo>
  local base user f; base="$(site_dir "$1")/httpdocs"; user="$(site_owner "$1")"
  f="$(cd / && runuser -u "$user" -- realpath -e -- "$base/$2" 2>/dev/null)" || return 1
  [[ "$f" == "$base"/* ]] || return 1
  (cd / && runuser -u "$user" -- test -f "$f" -a -r "$f") || return 1
  # Anche script senza estensione, come artisan di Laravel
  [[ "$2" == *.php ]] || (cd / && runuser -u "$user" -- head -c 300 -- "$f") | grep -aq '<?php'
}
