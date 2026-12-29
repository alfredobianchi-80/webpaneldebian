# shellcheck shell=bash
# =============================================================================
# lib/backup.sh - Funzioni di backup-admin.sh
# =============================================================================
# Impostazioni e registro stanno in un database SQLite leggibile solo da root:
# contiene le password delle destinazioni e i percorsi in cui root scrive.
# =============================================================================

BK_DIR=/var/lib/server-backup
BK_DB="$BK_DIR/backup.sqlite"
BK_TMP="$BK_DIR/tmp"
BK_STOPPED="$BK_DIR/stopped"          # container fermati per la copia e da riavviare
BK_LOCK=/run/server-backup.lock
BK_DEFAULT_ROOT=/var/backups/pannello
BK_LOCAL_ROOTS="$BK_DEFAULT_ROOT ${BACKUP_LOCAL_ROOTS:-}"
BK_MIN_FREE_MB="${BACKUP_MIN_FREE_MB:-1024}"
BK_MAX_HOURS="${BACKUP_MAX_HOURS:-6}"
[[ "$BK_MIN_FREE_MB" =~ ^[0-9]{1,8}$ ]] || die "BACKUP_MIN_FREE_MB non valido in server.conf"
[[ "$BK_MAX_HOURS" =~ ^[1-9][0-9]{0,2}$ ]] || die "BACKUP_MAX_HOURS non valido in server.conf"
APPS_DIR="${DOCKER_APPS_DIR:-/opt/docker-apps}"
SEP=$'\x1f'

# ---------- Database ---------------------------------------------------------
q() { printf "'%s'" "${1//\'/\'\'}"; }
# Le istruzioni passano da stdin: possono contenere password, che negli argomenti sarebbero visibili
_sqlite() { sqlite3 -batch -bail -noheader -cmd '.timeout 20000' "$@" "$BK_DB"; }
sql()  { _sqlite -separator $'\t' <<<"$1"; }
sqls() { _sqlite -separator "$SEP" <<<"$1"; }
sql_table() { sqlite3 -batch -bail -header -column -cmd '.timeout 20000' "$BK_DB" <<<"$1"; }

db_init() {
  command -v sqlite3 >/dev/null || die "Manca sqlite3: rilancia panel/install-panel.sh (oppure apt install sqlite3)"
  [[ -d "$BK_DIR" ]] || install -d -m 700 "$BK_DIR"
  if [[ ! -s "$BK_DB" ]]; then (umask 077; : >>"$BK_DB"); fi
  if [[ "$(sql 'PRAGMA user_version')" -lt 1 ]]; then
    sql "BEGIN IMMEDIATE;
      CREATE TABLE IF NOT EXISTS dests (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL, host TEXT NOT NULL DEFAULT '',
        port INTEGER NOT NULL DEFAULT 0, user TEXT NOT NULL DEFAULT '', password TEXT NOT NULL DEFAULT '', path TEXT NOT NULL DEFAULT '',
        fingerprint TEXT NOT NULL DEFAULT '', mount TEXT NOT NULL DEFAULT '', created_by TEXT NOT NULL DEFAULT '');
      CREATE TABLE IF NOT EXISTS jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, name TEXT NOT NULL, title TEXT NOT NULL,
        active INTEGER NOT NULL, sched TEXT NOT NULL, every INTEGER NOT NULL DEFAULT 0, at TEXT NOT NULL DEFAULT '', dest_id INTEGER NOT NULL,
        subdir TEXT NOT NULL DEFAULT '', format TEXT NOT NULL, keep INTEGER NOT NULL, opt_logs INTEGER NOT NULL, opt_volumes INTEGER NOT NULL,
        opt_stop INTEGER NOT NULL, opt_keys INTEGER NOT NULL, created_by TEXT NOT NULL DEFAULT '', next_run INTEGER,
        queued TEXT NOT NULL DEFAULT '', queued_at INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS elements (kind TEXT NOT NULL, name TEXT NOT NULL, enabled INTEGER NOT NULL, PRIMARY KEY (kind, name));
      CREATE TABLE IF NOT EXISTS runs (id INTEGER PRIMARY KEY AUTOINCREMENT, job_id INTEGER NOT NULL, title TEXT NOT NULL, kind TEXT NOT NULL,
        name TEXT NOT NULL, trigger TEXT NOT NULL, started INTEGER NOT NULL, finished INTEGER, bytes INTEGER, status TEXT NOT NULL,
        message TEXT NOT NULL DEFAULT '', log TEXT NOT NULL DEFAULT '', dest_id INTEGER NOT NULL, dest TEXT NOT NULL,
        target TEXT NOT NULL DEFAULT '', copy INTEGER NOT NULL DEFAULT 0);
      CREATE INDEX IF NOT EXISTS runs_job ON runs (job_id, id);
      PRAGMA user_version=1; COMMIT;"
  fi
}

# ---------- Elementi ---------------------------------------------------------
kind_label() { case "$1" in site) echo "Il sito" ;; db) echo "Il database" ;; docker) echo "L'app" ;; dns) echo "La zona" ;; esac; }
kind_prefix() { case "$1" in site) echo sito ;; db) echo database ;; *) echo "$1" ;; esac; }
msql() { mariadb -N -B "$@"; }
# 0 = esiste, 1 = non esiste, 2 = non si può sapere (es. MariaDB fermo)
element_exists() {
  local r
  case "$1" in
    site)   [[ -f "$(site_meta_file "$2")" ]] ;;
    docker) [[ -f "$APPS_DIR/$2/compose.yaml" ]] ;;
    db)     [[ " mysql information_schema performance_schema sys ${MAIL_DB_NAME:-mailserver} ${FTP_DB_NAME:-ftpserver} ${DNS_DB_NAME:-powerdns} " != *" $2 "* ]] || return 1
            r="$(msql -e "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$2'" 2>/dev/null)" || return 2
            [[ "$r" == 1 ]] ;;
    dns)    [[ -f /etc/powerdns/pdns.d/gmysql.conf ]] || return 1
            r="$(msql "${DNS_DB_NAME:-powerdns}" -e "SELECT COUNT(*) FROM domains WHERE name='$2'" 2>/dev/null)" || return 2
            [[ "$r" == 1 ]] ;;
  esac
}

# ---------- Percorsi ---------------------------------------------------------
# Percorso o sottocartella: caratteri semplici, senza "..", mai un'opzione
valid_path() {
  [[ -z "$1" ]] && return 0
  [[ ${#1} -le 300 && "$1" =~ ^/?[A-Za-z0-9._@+=][A-Za-z0-9._@+=\ /-]*$|^/$ && "/$1/" != */../* && "/$1/" != */./* && "$1" != *//* && "/$1" != */-* ]] \
    || die "Percorso non valido: $1 (ammessi lettere, numeri, spazi e . _ @ + = -)"
}
# local_path <percorso>: stampa il percorso se è in una cartella ammessa. I backup girano come root: una
# destinazione dentro un sito sarebbe scaricabile da chiunque, una in /etc rovinerebbe il sistema
local_path() {
  local p="${1%/}" r real ok=no d
  [[ "$p" == /* ]] || die "La cartella locale deve iniziare con /"
  [[ "$p" == "$BK_DEFAULT_ROOT" || "$p" == "$BK_DEFAULT_ROOT"/* ]] && install -d -m 700 "$BK_DEFAULT_ROOT"
  for r in $BK_LOCAL_ROOTS; do
    r="${r%/}"
    [[ "$r" == /?* && ( "$p" == "$r" || "$p" == "$r"/* ) ]] || continue
    [[ -d "$r" ]] || die "La cartella $r non esiste: crea la cartella o monta il disco"
    ok=yes; break
  done
  [[ $ok == yes ]] || die "Cartella non ammessa: $p. Sono ammesse: $(xargs <<<"$BK_LOCAL_ROOTS"). Per aggiungerne altre: BACKUP_LOCAL_ROOTS in server.conf"
  real="$(realpath -m -- "$p")"
  [[ "$real" == "$p" ]] || die "Il percorso $p passa da un collegamento simbolico: usa $real"
  for r in "${WEB_ROOT:-/home/web}" "$APPS_DIR" "${FTP_DATA_ROOT:-/srv/ftp}" "${FTP_ACCOUNTS_ROOT:-/srv/ftp-accounts}" /opt/server-panel /opt/server-setup "$BK_DIR"; do
    [[ "$p" != "$r" && "$p" != "$r"/* ]] || die "Cartella non ammessa: $p è dentro $r"
  done
  # Chi può modificare una cartella superiore potrebbe spostare le copie o leggerle
  d="$p"
  while [[ "$d" != / ]]; do
    if [[ -d "$d" ]] && [[ "$(stat -c %u -- "$d")" != 0 || -n "$(find "$d" -maxdepth 0 -perm /022 ! -perm -1000)" ]]; then
      die "La cartella $d non è di root o è modificabile da altri utenti"
    fi
    d="$(dirname "$d")"
  done
  echo "$p"
}

# ---------- Pianificazione ---------------------------------------------------
# Data e ora locali -> secondi. Un'ora che non esiste (cambio dell'ora legale) vale un'ora dopo
_epoch() { date -d "$1 $2" +%s 2>/dev/null || date -d "$1 $(printf '%02d' $(( (10#${2%:*} + 1) % 24 ))):${2#*:}" +%s; }
# next_run <hours|daily> <ogni> <HH:MM> <adesso>: secondi della prossima esecuzione
next_run() {
  local sched="$1" every="$2" at="$3" now="$4" d day noon h m t anchor
  h=$((10#${at%:*})); m="${at#*:}"
  if [[ $sched == hours && $((24 % every)) -ne 0 ]]; then
    # Intervallo che non divide il giorno: si conta da un'origine fissa, all'ora indicata
    anchor="$(_epoch 2026-01-01 "$at")"
    if [[ $anchor -gt $now ]]; then echo "$anchor"; else echo $((anchor + ((now - anchor) / (every * 3600) + 1) * every * 3600)); fi
    return
  fi
  if [[ $sched == daily ]]; then every=24; fi
  # Da mezzogiorno a mezzogiorno: il cambio dell'ora non fa saltare un giorno
  noon="$(date -d "$(date -d "@$now" +%F) 12:00" +%s)"
  for d in 0 1 2; do
    day="$(date -d "@$((noon + d * 86400))" +%F)"
    for ((t = h % every; t < 24; t += every)); do
      anchor="$(_epoch "$day" "$(printf '%02d:%s' "$t" "$m")")"
      if [[ $anchor -gt $now ]]; then echo "$anchor"; return; fi
    done
  done
}
job_reschedule() {
  local s e a n=NULL
  IFS="$SEP" read -r s e a < <(sqls "SELECT sched, every, at FROM jobs WHERE id=$1")
  if [[ $s != manual ]]; then n="$(next_run "$s" "$e" "$a" "$(date +%s)")"; fi
  sql "UPDATE jobs SET next_run=$n WHERE id=$1"
}
# Mette in coda i backup scaduti. Un orario saltato (server spento) si recupera una volta sola
enqueue_due() {
  local now id s e a; now="$(date +%s)"
  while IFS="$SEP" read -r id s e a; do
    [[ -n "$id" ]] || continue
    sql "UPDATE jobs SET queued_at=next_run, queued=CASE WHEN queued='' THEN 'auto' ELSE queued END WHERE id=$id;
         UPDATE jobs SET next_run=$(next_run "$s" "$e" "$a" "$now") WHERE id=$id"
  done < <(sqls "SELECT j.id, j.sched, j.every, j.at FROM jobs j LEFT JOIN elements x ON x.kind=j.kind AND x.name=j.name
                 WHERE j.active=1 AND COALESCE(x.enabled,1)=1 AND j.sched<>'manual' AND j.next_run IS NOT NULL AND j.next_run<=$now")
}
# Un backup è davvero in corso? (il timer avvia il servizio ogni minuto anche senza nulla da fare)
worker_busy() {
  [[ -n "$(sql "SELECT id FROM runs WHERE status='running' LIMIT 1")" ]] || return 1
  if ( exec 9>"$BK_LOCK"; flock -n 9 ); then return 1; fi
}

# ---------- Destinazioni -----------------------------------------------------
dest_load() {
  IFS="$SEP" read -r D_ID D_NAME D_TYPE D_HOST D_PORT D_USER D_PATH D_FP D_MOUNT \
    < <(sqls "SELECT id, name, type, host, port, user, path, fingerprint, mount FROM dests WHERE id=$1")
  LFTP_PASSWORD="$(sql "SELECT password FROM dests WHERE id=$1")"; export LFTP_PASSWORD
}
# Controlla la destinazione locale e stampa il motivo se non è utilizzabile
local_problem() {
  local m
  ( local_path "$D_PATH" ) 2>&1 >/dev/null | sed 's/^\[ERR \] //'
  m="$(findmnt -no TARGET --target "$(_existing "$D_PATH")" 2>/dev/null || true)"
  [[ "$m" == "$D_MOUNT" ]] || echo "il disco montato in $D_MOUNT non c'è: la copia finirebbe su un altro disco. Montalo, oppure salva di nuovo la destinazione"
}
_existing() { local d="$1"; while [[ ! -d "$d" ]]; do d="$(dirname "$d")"; done; echo "$d"; }

lq() { local s="${1//\\/\\\\}"; printf '"%s"' "${s//\"/\\\"}"; }
# Comandi lftp per collegarsi. La password arriva dall'ambiente (LFTP_PASSWORD), mai dagli argomenti
lftp_open() {
  local proto=ftp h="$D_HOST"
  [[ "$h" == *:* ]] && h="[$h]"
  printf 'set cmd:fail-exit yes; set cmd:interactive no; set xfer:log no; set net:max-retries %s; set net:timeout 30; set net:reconnect-interval-base 5; ' "${LFTP_RETRIES:-3}"
  case "$D_TYPE" in
    ftp) printf 'set ftp:ssl-allow no; ' ;;
    *)   printf 'set ftp:ssl-force yes; set ftp:ssl-protect-data yes; set ssl:verify-certificate yes; set ssl:ca-file /etc/ssl/certs/ca-certificates.crt; '
         # Vale solo per il certificato con questa impronta: se cambia, il collegamento viene rifiutato
         [[ -z "$D_FP" ]] || printf 'set ssl:verify-certificate/%s no; ' "$D_FP"
         if [[ $D_TYPE == ftpsi ]]; then proto=ftps; fi ;;
  esac
  printf 'open --env-password -u %s %s; ' "$(lq "$D_USER")" "$proto://$h:$D_PORT"
}
# rlftp <comandi>: esegue i comandi sul server. RBOX = eventuale ambiente isolato
RBOX=()
rlftp() { LFTP_HOME=/tmp HOME=/tmp "${RBOX[@]}" lftp -c "$(lftp_open)$1"; }
# Percorso remoto o locale di una copia: cartella della destinazione + sottocartella + nome
join_path() {
  local p="${1%/}" x; [[ "$1" == / ]] && p="/"
  shift
  for x in "$@"; do [[ -z "$x" ]] || { if [[ -z "$p" ]]; then p="$x"; elif [[ "$p" == / ]]; then p="/$x"; else p+="/$x"; fi; }; done
  echo "$p"
}
remote_has() {   # remote_has <percorso>: 0 = c'è, 1 = non c'è, 2 = errore
  local list dir; dir="$(dirname "$1")"
  if ! list="$(rlftp "cls -1 -a --quiet $(lq "$dir/") || cls -1 -a $(lq "$dir")" 2>/dev/null)"; then
    rlftp "pwd; cls -1 >/dev/null" >/dev/null 2>&1 || return 2
    return 1   # la cartella non c'è più
  fi
  sed 's|/$||; s|.*/||' <<<"$list" | grep -qxF -- "$(basename "$1")"
}
# remote_rm <percorso> <archive|files>: elimina una copia; non esistere più non è un errore
remote_rm() {
  local out rc
  if [[ $2 == archive ]]; then out="$(rlftp "rm $(lq "$1")" 2>&1)" && return 0
  else
    # -a: senza, i file che iniziano con un punto resterebbero e la cartella non si eliminerebbe
    out="$(rlftp "set ftp:list-options -a; rm -r $(lq "$1")" 2>&1)" && return 0
    out="$(rlftp "rm -r $(lq "$1")" 2>&1)" && return 0
  fi
  rc=0; remote_has "$1" || rc=$?
  [[ $rc -eq 1 ]] && return 0
  echo "$out" | tail -n 1; return 1
}

dest_test() {
  local dir f out rc=0 t; t="prova-$(date +%s)-$RANDOM"
  if [[ $D_TYPE == local ]]; then
    out="$(local_problem)"; [[ -z "$out" ]] || die "$out"
    install -d -m 700 "$D_PATH"
    f="$D_PATH/.$t"
    echo "$t" >"$f" || die "Scrittura in $D_PATH non riuscita"
    [[ "$(cat "$f")" == "$t" ]] || die "Rilettura non riuscita"
    rm -f "$f"
    ok "Cartella $D_PATH utilizzabile, liberi $(mb "$(free_bytes "$D_PATH")")"
    return 0
  fi
  install -d -m 700 "$BK_TMP"; f="$(mktemp "$BK_TMP/prova.XXXXXX")"; echo "$t" >"$f"
  dir="$(join_path "$D_PATH")"
  LFTP_RETRIES=1
  out="$( { [[ -z "$dir" || "$dir" == / ]] || rlftp "mkdir -p -f $(lq "$dir")"
            rlftp "put $(lq "$f") -o $(lq "$(join_path "$dir" "$t.txt")"); cat $(lq "$(join_path "$dir" "$t.txt")"); rm $(lq "$(join_path "$dir" "$t.txt")")"; } 2>&1)" || rc=$?
  rm -f "$f"
  if [[ $rc -eq 0 && "$out" == *"$t"* ]]; then ok "Collegamento a $D_HOST riuscito: file di prova scritto, riletto ed eliminato"; return 0; fi
  if [[ "$out" =~ \((([0-9A-F]{2}:){19}[0-9A-F]{2})\) ]]; then
    echo "impronta ${BASH_REMATCH[1]}"
    if [[ -n "$D_FP" ]]; then warn "Il certificato di $D_HOST è cambiato rispetto a quello accettato"
    else warn "Il certificato di $D_HOST non è rilasciato da un'autorità riconosciuta o non corrisponde al nome del server"; fi
    return 4
  fi
  warn "Prova non riuscita: $(lftp_error "$out")"
  return 1
}
# Messaggio leggibile dall'errore di lftp
lftp_error() {
  local l; l="$(grep -vE '^(cat|put|mirror)?:? *$' <<<"$1" | tail -n 3 | tr '\n' ' ')"
  case "$l" in
    *"Certificate verification"*) echo "certificato del server non accettato: apri la destinazione e premi «Prova»" ;;
    *"Login failed"*|*"Login incorrect"*) echo "utente o password rifiutati dal server" ;;
    *"Connection refused"*) echo "collegamento rifiutato da $D_HOST:$D_PORT" ;;
    *"Name or service not known"*|*"nodename"*|*"No address"*|*"name resolution"*) echo "nome del server non trovato: $D_HOST" ;;
    *"ssl-force"*|*"not support SSL"*|*"AUTH TLS"*) echo "il server non accetta FTPS su questa porta: $l" ;;
    *"max-retries"*|*"Timeout"*|*"timed out"*) echo "il server non risponde: $l" ;;
    *) echo "$l" ;;
  esac
}

# ---------- Copie ------------------------------------------------------------
mb() { if [[ $1 -ge 1073741824 ]]; then echo "$(($1 / 1073741824)) GB"; else echo "$(($1 / 1048576)) MB"; fi; }
free_bytes() { df -B1 --output=avail -- "$(_existing "$1")" | tail -n1 | tr -d ' '; }
# Byte che si possono scrivere lasciando libero il minimo stabilito
room_for() { local a; a=$(( $(free_bytes "$1") - BK_MIN_FREE_MB * 1048576 )); if [[ $a -lt 0 ]]; then a=0; fi; echo "$a"; }

copy_delete() {   # copy_delete <percorso> <formato>; usa la destinazione caricata
  if [[ $D_TYPE == local ]]; then
    local p; p="$(local_problem)"
    [[ -z "$p" ]] || { echo "$p"; return 1; }
    rm -rf --one-file-system -- "$1" 2>&1
  else remote_rm "$1" "$2"; fi
}
# copies_prune <id backup> <copie da tenere> [all]: elimina le copie più vecchie, solo quelle del registro
PRUNE_ERR=""
copies_prune() {
  local id dest target err fmt
  PRUNE_ERR=""
  while IFS="$SEP" read -r id dest target; do
    [[ -n "$id" ]] || continue
    dest_load "$dest"
    fmt=files; if [[ "$target" == *.gz ]]; then fmt=archive; fi
    if err="$(copy_delete "$target" "$fmt")"; then sql "UPDATE runs SET copy=0 WHERE id=$id"
    else PRUNE_ERR="$(basename "$target"): ${err:-errore}"; fi
  done < <(sqls "SELECT id, dest_id, target FROM runs WHERE job_id=$1 AND copy=1 ORDER BY id DESC LIMIT -1 OFFSET $2")
}

# ---------- Esecuzione -------------------------------------------------------
# Chiude ciò che è rimasto a metà per un riavvio o un arresto forzato
recover() {
  local id dest target
  containers_restart
  while IFS="$SEP" read -r id dest target; do
    [[ -n "$id" ]] || continue
    sql "UPDATE runs SET status='aborted', finished=CAST(strftime('%s','now') AS INTEGER),
           message='Interrotto: server riavviato, servizio fermato o tempo massimo superato' WHERE id=$id"
    [[ -n "$target" && -n "$(sql "SELECT id FROM dests WHERE id=$dest")" ]] || continue
    dest_load "$dest"; LFTP_RETRIES=1
    copy_delete "$target.part" "$(if [[ "$target" == *.gz ]]; then echo archive; else echo files; fi)" >/dev/null 2>&1 || true
    LFTP_RETRIES=3
  done < <(sqls "SELECT id, dest_id, target FROM runs WHERE status='running'")
  rm -rf --one-file-system "${BK_TMP:?}"
}
containers_restart() {
  local c out ids=()
  [[ -s "$BK_STOPPED" ]] || return 0
  mapfile -t ids <"$BK_STOPPED"
  # In ordine inverso rispetto a "docker ps": prima i container creati per primi (es. il database)
  for ((c = ${#ids[@]} - 1; c >= 0; c--)); do
    docker container inspect "${ids[c]}" >/dev/null 2>&1 || continue
    out="$(docker start "${ids[c]}" 2>&1 >/dev/null)" || { echo "container ${ids[c]} non riavviato: $out"; continue; }
  done
  rm -f "$BK_STOPPED"
}

# Ambiente isolato in sola lettura: esistono solo i programmi e le cartelle da copiare, in /src
SRC=()        # coppie: cartella reale, nome dentro /src
reader() {    # reader <net|nonet> <comando...>
  local a i net="$1"; shift
  a=(--ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/sbin /sbin --symlink usr/lib /lib --symlink usr/lib64 /lib64
     --ro-bind-try /etc/localtime /etc/localtime --proc /proc --dev /dev --perms 1777 --tmpfs /tmp --dir /src
     --ro-bind /etc/passwd /etc/passwd --ro-bind /etc/group /etc/group)
  for ((i = 0; i < ${#SRC[@]}; i += 2)); do a+=(--ro-bind "${SRC[i]}" "/src/${SRC[i+1]}"); done
  if [[ $net == net ]]; then
    a+=(--ro-bind "$(realpath /etc/resolv.conf)" /etc/resolv.conf --ro-bind /etc/hosts /etc/hosts --ro-bind-try /etc/nsswitch.conf /etc/nsswitch.conf --ro-bind /etc/ssl/certs /etc/ssl/certs
        --ro-bind-try /usr/share/ca-certificates /usr/share/ca-certificates)
  else a+=(--unshare-net); fi
  bwrap "${a[@]}" --cap-drop ALL --cap-add CAP_DAC_READ_SEARCH --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --new-session "$@"
}
TAR_OPTS=(--acls --exclude=.caricamento-*)
src_tar() { reader nonet tar -C /src "${TAR_OPTS[@]}" -cf - .; }

run_job() {
  local id="$1" trigger="$2" rc=0 e
  trap - ERR; set +e; umask 077
  local J_KIND J_NAME J_TITLE J_DEST J_SUB J_FMT J_KEEP O_LOGS O_VOL O_STOP O_KEYS
  IFS="$SEP" read -r J_KIND J_NAME J_TITLE J_DEST J_SUB J_FMT J_KEEP O_LOGS O_VOL O_STOP O_KEYS \
    < <(sqls "SELECT kind, name, title, dest_id, subdir, format, keep, opt_logs, opt_volumes, opt_stop, opt_keys FROM jobs WHERE id=$id")
  dest_load "$J_DEST"
  RUN_BYTES=0; WARNS=(); FAIL=""; TARGET=""; FINAL=no
  install -d -m 700 "$BK_TMP"; WORK="$(mktemp -d "$BK_TMP/run.XXXXXX")"; ERRF="$WORK/.err"; : >"$ERRF"
  RUN="$(sql "INSERT INTO runs (job_id, title, kind, name, trigger, started, status, dest_id, dest) VALUES ($id, $(q "$J_TITLE"), '$J_KIND', $(q "$J_NAME"),
    '$trigger', CAST(strftime('%s','now') AS INTEGER), 'running', $D_ID, $(q "$D_NAME")); SELECT last_insert_rowid()")"
  # Chiusura unica, anche se il comando viene fermato: così l'esecuzione non resta «in corso»
  trap 'run_close' EXIT
  trap 'FAIL="Interrotto: tempo massimo superato o servizio fermato"; ABORTED=yes; exit 1' TERM INT HUP
  ABORTED=no

  e=0; element_exists "$J_KIND" "$J_NAME" || e=$?
  if [[ $e -eq 1 ]]; then
    sql "UPDATE jobs SET active=0, next_run=NULL WHERE id=$id"
    FAIL="$(kind_label "$J_KIND") $J_NAME non esiste più: backup disattivato"; exit 1
  elif [[ $e -eq 2 ]]; then FAIL="MariaDB non risponde"; exit 1; fi
  if [[ $D_TYPE == local ]]; then
    e="$(local_problem)"; [[ -z "$e" ]] || { FAIL="$e"; exit 1; }
  fi

  # Nome unico: due backup dello stesso elemento possono finire nella stessa cartella
  local dir base; dir="$(join_path "$D_PATH" "$J_SUB")"
  while :; do
    base="$(kind_prefix "$J_KIND")_${J_NAME}_$(date +%F_%H-%M-%S)"
    [[ -n "$(sql "SELECT id FROM runs WHERE dest_id=$D_ID AND target LIKE $(q "%/$base%") OR dest_id=$D_ID AND target LIKE $(q "$base%")")" ]] || break
    sleep 1
  done
  if [[ $J_FMT == files ]]; then TARGET="$(join_path "$dir" "$base")"
  elif [[ $J_KIND == db ]]; then TARGET="$(join_path "$dir" "$base.sql.gz")"
  else TARGET="$(join_path "$dir" "$base.tar.gz")"; fi
  sql "UPDATE runs SET target=$(q "$TARGET") WHERE id=$RUN"

  if [[ $D_TYPE == local ]]; then
    install -d -m 700 "$dir" 2>>"$ERRF" || { FAIL="Impossibile creare la cartella $dir"; exit 1; }
    e="$(realpath -m -- "$dir")"; [[ "$e" == "$dir" ]] || { FAIL="La cartella $dir passa da un collegamento simbolico"; exit 1; }
    OUT="$TARGET.part"        # stesso disco: alla fine basta rinominare
  else OUT="$WORK/copia"; fi

  source_prepare || exit 1
  if [[ $J_FMT == archive ]]; then make_archive || exit 1; else make_files || exit 1; fi
  e="$(containers_restart)"; [[ -z "$e" ]] || WARNS+=("$e")
  deliver "$dir" || exit 1
  FINAL=yes
  exit 0
}

run_close() {
  local rc status msg log e
  trap '' TERM INT HUP; trap - EXIT
  # Prima di tutto l'app riparte, qualunque cosa sia successa
  e="$(containers_restart)"; [[ -z "$e" ]] || WARNS+=("$e")
  if [[ $FINAL == yes ]]; then
    sql "UPDATE runs SET copy=1 WHERE id=$RUN"
    if [[ $J_KEEP -gt 0 ]]; then
      copies_prune "$(sql "SELECT job_id FROM runs WHERE id=$RUN")" "$J_KEEP"
      [[ -z "$PRUNE_ERR" ]] || WARNS+=("copie vecchie non eliminate ($PRUNE_ERR)")
    fi
    if [[ ${#WARNS[@]} -eq 0 ]]; then status=ok; msg=""; else status=warn; msg="$(printf '%s; ' "${WARNS[@]}")"; msg="${msg%; }"; fi
  else
    status=fail; [[ $ABORTED == no ]] || status=aborted
    msg="${FAIL:-Errore non previsto}"
    for e in "${WARNS[@]}"; do msg+="; $e"; done
    RUN_BYTES=""
    if [[ -n "$TARGET" ]]; then
      dest_load "$D_ID"; LFTP_RETRIES=1
      # Se il server non risponde i resti rimangono: hanno il nome .part e non si confondono con una copia
      if [[ $D_TYPE == local ]]; then rm -rf --one-file-system -- "$TARGET.part"
      elif [[ ${SENDING:-no} == yes ]]; then remote_rm "$TARGET.part" "$J_FMT" >/dev/null 2>&1; fi
    fi
  fi
  log="$(tail -c 6000 "$ERRF" 2>/dev/null | tr -d '\000' | tr '\t' ' ' | iconv -c -t UTF-8 2>/dev/null)"
  msg="$(tr '\n\t' '  ' <<<"$msg" | cut -c1-600)"
  sql "UPDATE runs SET status='$status', finished=CAST(strftime('%s','now') AS INTEGER), bytes=${RUN_BYTES:-NULL}, message=$(q "${msg% }"),
       log=$(q "$log") WHERE id=$RUN"
  rm -rf --one-file-system "${WORK:?}"
  case "$status" in
    ok) ok "Backup di $J_NAME riuscito: $TARGET" ;;
    warn) warn "Backup di $J_NAME riuscito con avvisi: $msg" ;;
    *) warn "Backup di $J_NAME non riuscito: $msg"; exit 1 ;;
  esac
  exit 0
}

# Prepara ciò che va copiato in SRC (cartelle) secondo il tipo di elemento
source_prepare() {
  local d v p o ids eng
  case "$J_KIND" in
    site)
      d="$(site_meta_get "$J_NAME" SITE_DIR)"
      [[ "$d" == /* && -d "$d/httpdocs" && ! -L "$d/httpdocs" ]] || { FAIL="Cartella del sito mancante: $d/httpdocs"; return 1; }
      SRC=("$d/httpdocs" httpdocs)
      # Impostazioni del sito: tipo, server collegati, regole e configurazione di Apache
      mkdir "$WORK/config"
      local cf
      for cf in "$(site_meta_file "$J_NAME")" "$SITES_META_DIR/$J_NAME.proxy" "$SITES_META_DIR/$J_NAME.ca.pem"; do
        if [[ -f "$cf" ]]; then cp "$cf" "$WORK/config/"; fi
      done
      if [[ -f "/etc/apache2/sites-available/$J_NAME.conf" ]]; then
        # senza la chiave della pagina di stato
        sed "s/\(X-Status-Key} == '\)[^']*/\1***/" "/etc/apache2/sites-available/$J_NAME.conf" >"$WORK/config/apache.conf"
      fi
      SRC+=("$WORK/config" configurazione)
      if [[ $O_LOGS == 1 && -d "$d/logs" && ! -L "$d/logs" ]]; then SRC+=("$d/logs" logs); fi ;;
    db)
      # Fuori da InnoDB la copia "in un solo istante" non è garantita
      eng="$(msql -e "SELECT GROUP_CONCAT(table_name SEPARATOR ', ') FROM information_schema.tables WHERE table_schema='$J_NAME' AND table_type='BASE TABLE' AND engine NOT IN ('InnoDB')" 2>>"$ERRF")"
      if [[ -n "$eng" && "$eng" != NULL ]]; then WARNS+=("tabelle non InnoDB, forse non coerenti tra loro: ${eng:0:200}"); fi ;;
    dns)
      d="$WORK/dns"; mkdir "$d"
      # shellcheck disable=SC2153  # BASE è di backup-admin.sh
      bash "$BASE/dns-admin.sh" zone-export "$J_NAME" >"$d/$J_NAME.zone" 2>>"$ERRF" && grep -q 'SOA' "$d/$J_NAME.zone" \
        || { FAIL="Esportazione della zona non riuscita"; return 1; }
      if [[ $O_KEYS == 1 ]]; then
        bash "$BASE/dns-admin.sh" zone-keys "$J_NAME" "$d/chiavi-dnssec" >>"$ERRF" 2>&1 || { FAIL="Esportazione delle chiavi DNSSEC non riuscita"; return 1; }
      elif [[ "$(msql "${DNS_DB_NAME:-powerdns}" -e "SELECT COUNT(*) FROM cryptokeys k JOIN domains d ON d.id=k.domain_id WHERE d.name='$J_NAME'" 2>/dev/null)" -gt 0 ]]; then
        WARNS+=("zona firmata: le chiavi DNSSEC non sono comprese nella copia")
      fi
      SRC=("$d" .) ;;
    docker)
      docker info >/dev/null 2>>"$ERRF" || { FAIL="Docker non risponde"; return 1; }
      SRC=("$APPS_DIR/$J_NAME" "$J_NAME")
      if [[ $O_VOL == 1 ]]; then
        while IFS= read -r v; do
          [[ -n "$v" ]] || continue
          IFS="$SEP" read -r p o < <(docker volume inspect -f "{{.Mountpoint}}${SEP}{{json .Options}}" "$v" 2>>"$ERRF")
          # Un volume su un altro percorso (rete, cartella) è montato solo mentre lo usa un container
          if [[ -z "$p" || ! -d "$p" || "$o" == *'"device"'* ]]; then WARNS+=("volume $v non copiato: usa un percorso o un driver esterno"); continue; fi
          SRC+=("$p" "volumes/$v")
        done < <( { docker volume ls -q --filter "label=com.docker.compose.project=$J_NAME"
                    docker ps -aq --filter "label=com.docker.compose.project=$J_NAME" | xargs -r docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{"\n"}}{{end}}{{end}}'
                  } 2>>"$ERRF" | sed '/^$/d' | sort -u)
      fi
      if [[ $O_STOP == 1 ]]; then
        mapfile -t ids < <(docker ps -q --no-trunc --filter "label=com.docker.compose.project=$J_NAME" --filter status=running)
        if [[ ${#ids[@]} -gt 0 ]]; then
          # Su disco prima di fermarli: dopo un riavvio del server "recover" li fa ripartire
          printf '%s\n' "${ids[@]}" >"$BK_STOPPED"; sync "$BK_STOPPED"
          # Tempo di arresto di ogni container: quello del file compose (stop_grace_period), altrimenti 10 secondi
          docker stop "${ids[@]}" >/dev/null 2>>"$ERRF" || { FAIL="Arresto dell'app non riuscito"; return 1; }
        fi
      elif [[ -n "$(docker ps -q --filter "label=com.docker.compose.project=$J_NAME")" ]]; then
        echo "App copiata mentre era in funzione" >>"$ERRF"
      fi ;;
  esac
}

db_dump() {
  local cs
  cs="$(msql -e "SELECT CONCAT('CHARACTER SET ', default_character_set_name, ' COLLATE ', default_collation_name) FROM information_schema.schemata WHERE schema_name='$J_NAME'")"
  echo "-- Database $J_NAME, $cs"
  mariadb-dump --single-transaction --quick --routines --triggers --events --hex-blob --default-character-set=utf8mb4 -- "$J_NAME"
}
# Esito di tar: 1 = qualche file è cambiato durante la lettura (normale in un sito attivo)
tar_result() {
  case "$1" in
    0) return 0 ;;
    1) WARNS+=("alcuni file sono cambiati durante la copia") ;;
    *) FAIL="Lettura dei file non riuscita: $(grep -v 'Exiting with failure' "$ERRF" | tail -n 1 | cut -c1-300)"; return 1 ;;
  esac
}
no_space() {
  FAIL="Spazio insufficiente su $(df --output=target -- "$(_existing "$OUT")" | tail -n1): devono restare liberi almeno $BK_MIN_FREE_MB MB"
  if [[ "$1" -ge 1048576 ]]; then FAIL+=" oltre ai $(mb "$1") della copia"; fi
  return 1
}

make_archive() {
  local room rcs; room="$(room_for "$OUT")"
  [[ $room -gt 0 ]] || { no_space 0; return 1; }
  # head ferma la scrittura prima di riempire il disco, che bloccherebbe siti, posta e database
  if [[ $J_KIND == db ]]; then db_dump 2>>"$ERRF" | gzip | head -c "$room" >"$OUT" 2>>"$ERRF"; rcs=("${PIPESTATUS[@]}")
  else
    [[ $J_KIND == docker ]] && TAR_OPTS+=(--numeric-owner)
    src_tar 2>>"$ERRF" | gzip | head -c "$room" >"$OUT" 2>>"$ERRF"; rcs=("${PIPESTATUS[@]}")
  fi
  [[ ${rcs[2]} -eq 0 ]] || { FAIL="Scrittura dell'archivio non riuscita: $(tail -n 1 "$ERRF")"; return 1; }
  RUN_BYTES="$(stat -c %s "$OUT")"
  [[ $RUN_BYTES -lt $room ]] || { no_space "$room"; return 1; }
  [[ ${rcs[1]} -eq 0 ]] || { FAIL="Compressione non riuscita"; return 1; }
  if [[ $J_KIND == db ]]; then [[ ${rcs[0]} -eq 0 ]] || { FAIL="Esportazione del database non riuscita: $(tail -n 1 "$ERRF" | cut -c1-300)"; return 1; }
  else tar_result "${rcs[0]}" || return 1; fi
}

make_files() {
  local room need rcs links; room="$(room_for "$OUT")"
  if [[ $J_KIND == db ]]; then
    mkdir "$OUT" && db_dump 2>>"$ERRF" | head -c "$room" >"$OUT/$J_NAME.sql"; rcs=("${PIPESTATUS[@]}")
    RUN_BYTES="$(stat -c %s "$OUT/$J_NAME.sql")"
    [[ $RUN_BYTES -lt $room ]] || { no_space "$room"; return 1; }
    [[ ${rcs[0]} -eq 0 && ${rcs[1]} -eq 0 ]] || { FAIL="Esportazione del database non riuscita: $(tail -n 1 "$ERRF" | cut -c1-300)"; return 1; }
    return 0
  fi
  # Somma dei file, senza lo spazio delle cartelle (cambia da un disco all'altro)
  need="$(reader nonet find /src -type f -printf '%s\n' 2>>"$ERRF" | awk '{t += $1} END {printf "%.0f", t}')"; RUN_BYTES="${need:-0}"
  if [[ $D_TYPE != local ]]; then
    links="$(reader nonet find /src -type l -printf x 2>/dev/null | wc -c)"
    if [[ $links -gt 0 ]]; then WARNS+=("$links collegamenti simbolici non copiati (con FTP serve l'archivio)"); fi
    # Senza container fermi si invia direttamente dalla cartella di origine, senza una copia provvisoria
    if [[ ! -s "$BK_STOPPED" ]]; then DIRECT=yes; return 0; fi
  fi
  need="$(reader nonet du -s -B1 /src 2>>"$ERRF" | tail -n1 | cut -f1)"
  [[ ${need:-0} -lt $room ]] || { no_space "${need:-0}"; return 1; }
  mkdir "$OUT" || { FAIL="Impossibile creare la cartella della copia"; return 1; }
  src_tar 2>>"$ERRF" | tar -C "$OUT" --acls --same-owner -xpf - 2>>"$ERRF"; rcs=("${PIPESTATUS[@]}")
  [[ ${rcs[1]} -eq 0 ]] || { FAIL="Scrittura dei file non riuscita: $(tail -n 1 "$ERRF" | cut -c1-300)"; return 1; }
  tar_result "${rcs[0]}"
}

# Porta la copia nella destinazione. Il nome definitivo arriva solo alla fine
deliver() {
  local dir="$1" out size
  if [[ $D_TYPE == local ]]; then
    if [[ $J_FMT == archive ]]; then gzip -t "$OUT" 2>>"$ERRF" || { FAIL="L'archivio appena creato è danneggiato"; return 1; }; fi
    chmod go-rwx "$OUT"
    sync -f "$OUT"; mv -T -- "$OUT" "$TARGET" 2>>"$ERRF" || { FAIL="Spostamento della copia non riuscito"; return 1; }
    return 0
  fi
  SENDING=yes
  if [[ -n "$dir" && "$dir" != / ]]; then
    out="$(rlftp "mkdir -p -f $(lq "$dir")" 2>&1)" || { echo "$out" >>"$ERRF"; FAIL="Invio non riuscito: $(lftp_error "$out")"; return 1; }
  fi
  if [[ $J_FMT == archive ]]; then
    gzip -t "$OUT" 2>>"$ERRF" || { FAIL="L'archivio appena creato è danneggiato"; return 1; }
    out="$(rlftp "put $(lq "$OUT") -o $(lq "$TARGET.part")" 2>&1)" || { echo "$out" >>"$ERRF"; FAIL="Invio non riuscito: $(lftp_error "$out")"; return 1; }
    size="$(rlftp "cls -1 --size --block-size=1 $(lq "$TARGET.part")" 2>>"$ERRF" | awk '{print $1; exit}')"
    [[ "$size" == "$RUN_BYTES" ]] || { FAIL="Il file sul server ha una dimensione diversa: ${size:-sconosciuta} invece di $RUN_BYTES byte"; return 1; }
  else
    if [[ ${DIRECT:-no} != yes ]]; then SRC=("$OUT" .); fi
    RBOX=(reader net)
    out="$(rlftp "mirror -R --no-perms --no-symlinks --no-umask -X .caricamento-* /src/ $(lq "$TARGET.part")" 2>&1)" \
      || { RBOX=(); echo "$out" >>"$ERRF"; FAIL="Invio non riuscito: $(lftp_error "$out")"; return 1; }
    RBOX=()
  fi
  out="$(rlftp "mv $(lq "$TARGET.part") $(lq "$TARGET")" 2>&1)" || { echo "$out" >>"$ERRF"; FAIL="Invio completato, ma il server non permette di rinominare: $(lftp_error "$out")"; return 1; }
}
