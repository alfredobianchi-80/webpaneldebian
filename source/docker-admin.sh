#!/usr/bin/env bash
# =============================================================================
# docker-admin.sh - Gestione di container e app Docker Compose
# =============================================================================
# Uso: sudo ./docker-admin.sh <comando> [argomenti]
#
# Container
#   ps          [--tsv]               tutti i container, con stato, porte e app
#   stats       [--tsv]               CPU e memoria dei container attivi
#   start|stop|restart <container>
#   logs        <container> [righe]   ultime righe di log (default 200)
#   rm          <container>           elimina un container fermo
#   images      [--tsv]               immagini scaricate
#   image-prune                       elimina le immagini non usate
#
# App Compose (una cartella per app: $DOCKER_APPS_DIR/<app>/compose.yaml)
#   app-ports                         porte pubblicate nei file compose di tutte le app
#   app-list    [--tsv]               app con container attivi/totali e porte
#   app-add     <app> [file]          crea l'app dal file compose (o da stdin)
#   app-edit    <app> [file]          sostituisce il file compose e lo applica
#   app-show    <app>                 mostra il file compose
#   app-up      <app>                 avvia o aggiorna i container
#   app-stop    <app>                 ferma i container
#   app-restart <app>
#   app-update  <app>                 scarica le nuove immagini e ricrea i container
#   app-logs    <app> [righe]
#   app-del     <app> [--data]        elimina i container; con --data anche
#                                     volumi e cartella dell'app
#
# Console (usata anche dal pannello)
#   cmd <argomenti docker...>         esegue un comando docker tra quelli ammessi:
#                                     ps, images, inspect, logs, stats, top, port,
#                                     diff, version, info, start, stop, restart,
#                                     pause, unpause, kill, rm, rmi, rename, pull,
#                                     tag, exec e i sottocomandi container, image,
#                                     network, volume, system df.
#                                     Non ammessi: run, create, cp, compose, build,
#                                     save/load, login e le opzioni globali (-H...).
#                                     exec solo in container non privilegiati che
#                                     non montano cartelle del server fuori dalle app.
#
# Nomi delle app: lettere minuscole, numeri, - e _ (max 32).
# Il file compose viene controllato prima di salvarlo: non sono ammessi
# privileged, cap_add, devices, rete/pid/ipc host, cartelle montate fuori
# dalla cartella dell'app e, con DOCKER_LOCAL_PORTS_ONLY=yes, porte pubblicate
# su indirizzi diversi da 127.0.0.1. Da terminale --no-check salta il controllo.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
require_root
load_config

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }
need() { [[ -n "${1:-}" ]] || usage 1; }
command -v docker >/dev/null || die "Docker non installato: esegui 05-docker.sh"

APPS_DIR="${DOCKER_APPS_DIR:-/opt/docker-apps}"
MAX_COMPOSE=262144

# ----- console: comando docker ammesso, senza shell e con timeout -----------
deny() { die "Non ammesso dalla console: $*"; }
console_exec_check() {   # controlla il container di "docker exec"
  local ct="" a skip=no priv pid src
  for a in "$@"; do
    if [[ $skip == yes ]]; then skip=no; continue; fi
    case "$a" in
      --privileged*|--env-file*) deny "$a" ;;
      -e|--env|-u|--user|-w|--workdir|--detach-keys) skip=yes ;;
      --*=*|-[dit]|-[dit][dit]|-[dit][dit][dit]|--detach|--interactive|--tty) ;;
      -*) deny "opzione di exec $a" ;;
      *) ct="$a"; break ;;
    esac
  done
  [[ -n "$ct" ]] || die "Indica il container: docker exec <container> <comando>"
  container_exists "$ct"
  read -r priv pid < <(docker inspect -f '{{.HostConfig.Privileged}} {{.HostConfig.PidMode}}' "$ct")
  [[ $priv == false && $pid != host ]] || deny "exec in un container privilegiato o con pid host ($ct)"
  while IFS= read -r src; do
    [[ -z "$src" || "$src" == "$APPS_DIR"/* ]] || deny "exec in $ct, che monta $src dal server"
  done < <(docker inspect -f '{{range .Mounts}}{{if eq .Type "bind"}}{{.Source}}{{"\n"}}{{end}}{{end}}' "$ct")
}
console() {
  [[ $# -ge 1 ]] || die "Scrivi un comando, es. ps -a"
  [[ "$1" == docker ]] && shift
  local a sub="${1:-}" sub2="${2:-}" ok=no
  for a in "$@"; do
    [[ "$a" != *$'\n'* ]] || deny "a capo negli argomenti"
    case "$a" in -H|--host|--host=*|-H=*|--context*|--config*|--tlscacert*|--tlscert*|--tlskey*) deny "$a" ;; esac
  done
  case "$sub" in
    ps|images|inspect|top|port|diff|version|info|start|stop|restart|pause|unpause|kill|rm|rmi|rename|pull|tag) ok=yes ;;
    logs)  for a in "$@"; do [[ "$a" =~ ^(-f|--follow|-[a-z]*f[a-z]*)$ ]] && deny "logs --follow (usa --tail)"; done; ok=yes ;;
    stats) [[ " $* " == *" --no-stream "* ]] || set -- "$@" --no-stream; ok=yes ;;
    exec)  console_exec_check "${@:2}"; ok=yes ;;
    container)
      case "$sub2" in
        ls|ps|list|inspect|logs|top|port|diff|start|stop|restart|pause|unpause|kill|rm|rename|prune|stats) ok=yes ;;
      esac
      [[ $sub2 == logs ]] && for a in "$@"; do [[ "$a" =~ ^(-f|--follow)$ ]] && deny "logs --follow"; done
      [[ $sub2 == stats && " $* " != *" --no-stream "* ]] && set -- "$@" --no-stream ;;
    image)   [[ "$sub2" =~ ^(ls|list|inspect|history|rm|prune|pull|tag)$ ]] && ok=yes ;;
    network) [[ "$sub2" =~ ^(ls|list|inspect|create|rm|prune|connect|disconnect)$ ]] && ok=yes ;;
    volume)  [[ "$sub2" =~ ^(ls|list|inspect|create|rm|prune)$ ]] && ok=yes ;;
    system)  [[ "$sub2" == df ]] && ok=yes ;;
  esac
  [[ $ok == yes ]] || deny "docker $sub${sub2:+ $sub2}"
  # Le prune chiedono conferma: dalla console si conferma con il pulsante
  [[ "$sub $sub2" =~ prune && " $* " != *" -f "* && " $* " != *" --force "* ]] && set -- "$@" --force
  echo "\$ docker $*"
  local rc=0
  timeout --kill-after=5 60 docker "$@" </dev/null 2>&1 | head -c 300000 || rc=${PIPESTATUS[0]}
  if [[ $rc -eq 124 ]]; then warn "Interrotto dopo 60 secondi"; fi
  exit "$rc"
}
if [[ "${1:-}" == cmd ]]; then
  shift
  APPS_DIR="${DOCKER_APPS_DIR:-/opt/docker-apps}"
  container_exists() { docker container inspect "$1" >/dev/null 2>&1 || die "Il container $1 non esiste"; }
  console "$@"
fi

# Opzioni globali
CHECK=yes; TSV=no; DATA=no; args=()
for a in "$@"; do
  case "$a" in
    --no-check) CHECK=no ;;
    --tsv)      TSV=yes ;;
    --data)     DATA=yes ;;
    *)          args+=("$a") ;;
  esac
done
set -- "${args[@]}"
cmd="${1:-help}"; shift || true
a1="${1:-}"; a2="${2:-}"

row() { if [[ $TSV == yes ]]; then local IFS=$'\t'; echo "$*"; else printf "$FMT" "$@"; fi; }

valid_container() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$ ]] || die "Nome container non valido: $1"; }
container_exists() { docker container inspect "$1" >/dev/null 2>&1 || die "Il container $1 non esiste"; }
valid_app() { [[ "$1" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]] || die "Nome app non valido: $1"; }
app_dir() { echo "$APPS_DIR/$1"; }
app_exists() { [[ -f "$(app_dir "$1")/compose.yaml" ]] || die "L'app $1 non esiste"; }
compose() {  # compose <app> <argomenti...>
  local a="$1" d; d="$(app_dir "$1")"; shift
  docker compose --project-directory "$d" -p "$a" -f "$d/compose.yaml" "$@"
}
lines() { [[ -z "${1:-}" ]] && { echo 200; return; }; [[ "$1" =~ ^[0-9]{1,5}$ ]] || die "Numero di righe non valido"; echo "$1"; }

# Legge il nuovo file compose (da file o da stdin) in $1
read_compose() {
  local dest="$1" src="${2:-}"
  if [[ -n "$src" && "$src" != "-" ]]; then
    [[ -f "$src" ]] || die "File non trovato: $src"
    cp "$src" "$dest"
  elif [[ ! -t 0 ]]; then
    head -c $((MAX_COMPOSE + 1)) >"$dest"
  else
    die "Indica il file compose oppure passalo da stdin"
  fi
  [[ -s "$dest" ]] || die "File compose vuoto"
  [[ $(stat -c %s "$dest") -le $MAX_COMPOSE ]] || die "File compose troppo grande (max 256 KB)"
}

# Controlla un file compose. Prima sul testo (chiavi che leggono altri file,
# risolte da "docker compose config" e quindi invisibili dopo), poi sulla
# configurazione completa in JSON.
check_compose() {
  local dir="$1" file="$2" json problems
  if [[ $CHECK == yes ]] && grep -En '(^|[[:space:]{,])"?(env_file|extends|include|label_file)"?[[:space:]]*:' "$file" >/dev/null; then
    die "env_file, extends, include e label_file non sono ammessi: scrivi le variabili in environment"
  fi
  json="$(docker compose --project-directory "$dir" -p check -f "$file" config --format json 2>&1)" \
    || die "File compose non valido: $(tail -n 3 <<<"$json")"
  [[ $CHECK == yes ]] || { warn "Controllo di sicurezza saltato (--no-check)"; return 0; }
  # Porte dei siti (Sistema, scheda Apache): prese da un container, fermerebbero Apache al riavvio
  local webports; webports="$({ grep -oE '^[0-9]+' /etc/server-setup/web-ports 2>/dev/null || true; } | jq -s .)"
  local localonly=false; is_yes "${DOCKER_LOCAL_PORTS_ONLY:-yes}" && localonly=true
  problems="$(jq -r --arg d "$dir" --argjson localonly "$localonly" --argjson webports "${webports:-[]}" '
    def inside: (. == $d or startswith($d + "/")) and (contains("/../") or endswith("/..") | not);
    [
      ((.services // {}) | to_entries[] | .key as $s | .value |
        (if .privileged == true then "\($s): privileged" else empty end),
        (if ((.cap_add // []) | length) > 0 then "\($s): cap_add" else empty end),
        (if ((.devices // []) | length) > 0 then "\($s): devices" else empty end),
        (if ((.device_cgroup_rules // []) | length) > 0 then "\($s): device_cgroup_rules" else empty end),
        (if (.network_mode // "") == "host" then "\($s): network_mode host" else empty end),
        (. as $v | ("pid","ipc","uts","userns_mode","cgroup") | select(($v[.] // "") == "host") | "\($s): \(.) host"),
        ((.security_opt // [])[] | select(test("unconfined|label[=:]disable")) | "\($s): security_opt \(.)"),
        (if .use_api_socket == true then "\($s): use_api_socket (monta il socket Docker = root sull\u0027host)" else empty end),
        (if ((.volumes_from // []) | length) > 0 then "\($s): volumes_from" else empty end),
        (if .provider then "\($s): provider (servizio gestito esterno)" else empty end),
        (if ((.network_mode // "") | startswith("container:")) then "\($s): network_mode container:" else empty end),
        (if ((.pid // "") | startswith("container:")) then "\($s): pid container:" else empty end),
        (if .build then (
          (if .build.privileged == true then "\($s): build privileged" else empty end),
          (if ((.build.additional_contexts // {}) | length) > 0 then "\($s): build additional_contexts" else empty end),
          (if ((.build.entitlements // []) | length) > 0 then "\($s): build entitlements" else empty end)
        ) else empty end),
        (((.post_start // []) + (.pre_stop // []))[]
          | select((.privileged == true) or ((.user // "") == "0") or ((.user // "") == "root"))
          | "\($s): hook di ciclo di vita privilegiato o come root"),
        ((.volumes // [])[] | select(.type == "bind") | select((.source // "") | inside | not)
          | "\($s): cartella \(.source) fuori dalla cartella dell\u0027app"),
        (if .build then ((.build.context // "") | if inside then empty else "\($s): build fuori dalla cartella dell\u0027app" end) else empty end),
        (if $localonly then ((.ports // [])[] | select((.host_ip // "") as $ip | $ip != "" and $ip != "127.0.0.1" and $ip != "::1")
          | "\($s): porta \(.published) pubblicata su \(.host_ip) (ammesso solo 127.0.0.1)") else empty end)
      ),
      ((.services // {}) | to_entries[] | .key as $s | (.value.ports // [])[] | (.published // "" | tostring | split("-") | map(tonumber? // empty)) as $r
        | select(($r | length) > 0) | $webports[] | select(. >= $r[0] and . <= $r[-1])
        | "\($s): porta \(.) riservata ai siti di Apache"),
      ((.volumes // {}) | to_entries[] | select((.value.driver_opts.device // "") as $dv | $dv != "" and ($dv | inside | not))
        | "volume \(.key): device \(.value.driver_opts.device)"),
      ((.networks // {}) | to_entries[] | select(.value.name == "host" or .value.driver == "host") | "rete \(.key): rete host"),
      (if $localonly then ((.networks // {}) | to_entries[]
        | select((.value.driver_opts // {})["com.docker.network.bridge.host_binding_ipv4"] as $b | $b != null and $b != "127.0.0.1")
        | "rete \(.key): host_binding_ipv4 diverso da 127.0.0.1") else empty end),
      ((.secrets // {}), (.configs // {}) | to_entries[] | select(.value.file != null) | select(.value.file | inside | not)
        | "\(.key): file \(.value.file) fuori dalla cartella dell\u0027app")
    ] | .[]' <<<"$json")" || die "Controllo del file compose non riuscito"
  if [[ -n "$problems" ]]; then
    echo "Non ammesso:" >&2; while IFS= read -r l; do echo "  - $l" >&2; done <<<"$problems"
    die "File compose rifiutato"
  fi
}

app_running() { [[ -n "$(docker ps -q --filter "label=com.docker.compose.project=$1")" ]]; }

case "$cmd" in
  # ------------------------------------------------------------ container ----
  ps)
    FMT='%-28s %-30s %-9s %-22s %-14s %s\n'
    [[ $TSV == yes ]] || row CONTAINER IMMAGINE STATO DETTAGLIO APP PORTE
    docker ps -a --format '{{.Names}}	{{.Image}}	{{.State}}	{{.Status}}	{{.Label "com.docker.compose.project"}}	{{.Ports}}' \
      | sort | while IFS=$'\t' read -r n i s st p po; do row "$n" "$i" "$s" "$st" "$p" "$po"; done ;;

  stats)
    FMT='%-28s %8s %22s %8s\n'
    [[ $TSV == yes ]] || row CONTAINER CPU MEMORIA "MEM %"
    docker stats --no-stream --format '{{.Name}}	{{.CPUPerc}}	{{.MemUsage}}	{{.MemPerc}}' \
      | sort | while IFS=$'\t' read -r n c m mp; do row "$n" "$c" "$m" "$mp"; done ;;

  start|stop|restart)
    need "$a1"; valid_container "$a1"; container_exists "$a1"
    docker "$cmd" "$a1" >/dev/null
    case "$cmd" in start) ok "Container $a1 avviato" ;; stop) ok "Container $a1 fermato" ;; *) ok "Container $a1 riavviato" ;; esac ;;

  logs)
    need "$a1"; valid_container "$a1"; container_exists "$a1"
    docker logs --tail "$(lines "$a2")" --timestamps "$a1" 2>&1 ;;

  rm)
    need "$a1"; valid_container "$a1"; container_exists "$a1"
    [[ "$(docker inspect -f '{{.State.Running}}' "$a1")" == false ]] || die "Il container $a1 è attivo: fermalo prima"
    ask_yes_no "Eliminare il container $a1?" n || exit 0
    docker rm "$a1" >/dev/null
    ok "Container $a1 eliminato" ;;

  images)
    FMT='%-50s %-14s %10s  %s\n'
    [[ $TSV == yes ]] || row IMMAGINE ID DIMENSIONE CREATA
    docker image ls --format '{{.Repository}}:{{.Tag}}	{{.ID}}	{{.Size}}	{{.CreatedSince}}' \
      | sort | while IFS=$'\t' read -r n id sz c; do row "$n" "$id" "$sz" "$c"; done ;;

  image-prune)
    out="$(docker image prune -af 2>&1 | tail -n 1)"
    ok "Immagini non usate eliminate. ${out}" ;;

  # ------------------------------------------------------------------ app ----
  app-list)
    FMT='%-24s %-8s %s\n'
    [[ $TSV == yes ]] || row APP ATTIVI PORTE
    [[ -d "$APPS_DIR" ]] || exit 0
    for f in "$APPS_DIR"/*/compose.yaml; do
      [[ -f "$f" ]] || continue
      app="$(basename "$(dirname "$f")")"
      [[ "$app" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]] || continue
      total="$(docker ps -aq --filter "label=com.docker.compose.project=$app" | wc -l)"
      run="$(docker ps -q --filter "label=com.docker.compose.project=$app" | wc -l)"
      ports="$(docker ps --filter "label=com.docker.compose.project=$app" --format '{{.Ports}}' \
               | tr ',' '\n' | sed -n 's/^ *\([][0-9.:]*:[0-9]*\)->.*/\1/p' | sort -u | xargs)"
      row "$app" "$run/$total" "$ports"
    done ;;

  app-ports)   # porte pubblicate nei file compose, anche delle app senza container: righe "da a app"
    for f in "$APPS_DIR"/*/compose.yaml; do
      [[ -f "$f" ]] || continue
      d="$(dirname "$f")"
      { docker compose --project-directory "$d" -p check -f "$f" config --format json 2>/dev/null || true; } \
        | jq -r --arg a "$(basename "$d")" '(.services // {})[] | (.ports // [])[] | (.published // "" | tostring | split("-")) | select(.[0] != null and .[0] != "") | "\(.[0]) \(.[-1]) \($a)"' || true
    done ;;

  app-add)
    need "$a1"; valid_app "$a1"; app="$a1"; d="$(app_dir "$app")"
    [[ ! -e "$d" ]] || die "L'app $app esiste già"
    install -d -m 750 "$APPS_DIR"; install -d -m 750 "$d"
    tmp="$d/.compose.new.yaml"
    trap 'rm -f "$tmp"; [[ -f "$d/compose.yaml" ]] || rmdir "$d" 2>/dev/null' EXIT
    read_compose "$tmp" "$a2"
    check_compose "$d" "$tmp"
    mv "$tmp" "$d/compose.yaml"; chmod 640 "$d/compose.yaml"
    ok "App $app creata in $d (avviala con: app-up $app)" ;;

  app-edit)
    need "$a1"; valid_app "$a1"; app="$a1"; app_exists "$app"; d="$(app_dir "$app")"
    tmp="$d/.compose.new.yaml"; trap 'rm -f "$tmp"' EXIT
    read_compose "$tmp" "$a2"
    check_compose "$d" "$tmp"
    cp -p "$d/compose.yaml" "$d/compose.yaml.bak"
    mv "$tmp" "$d/compose.yaml"; chmod 640 "$d/compose.yaml"
    ok "File compose di $app aggiornato (copia precedente: compose.yaml.bak)"
    if app_running "$app"; then
      compose "$app" up -d --remove-orphans 2>&1 | tail -n 20
      ok "Modifiche applicate ai container di $app"
    fi ;;

  app-show)
    need "$a1"; valid_app "$a1"; app_exists "$a1"
    cat "$(app_dir "$a1")/compose.yaml" ;;

  app-up|app-stop|app-restart|app-update)
    need "$a1"; valid_app "$a1"; app="$a1"; app_exists "$app"
    # Il file può essere stato modificato a mano: lo ricontrollo prima di usarlo
    check_compose "$(app_dir "$app")" "$(app_dir "$app")/compose.yaml"
    case "$cmd" in
      app-up)      compose "$app" up -d --remove-orphans 2>&1 | tail -n 30; ok "App $app avviata" ;;
      app-stop)    compose "$app" stop 2>&1 | tail -n 30; ok "App $app fermata" ;;
      app-restart) compose "$app" restart 2>&1 | tail -n 30; ok "App $app riavviata" ;;
      app-update)
        compose "$app" pull 2>&1 | tail -n 30
        compose "$app" up -d --remove-orphans 2>&1 | tail -n 30
        docker image prune -f >/dev/null 2>&1 || true
        ok "App $app aggiornata" ;;
    esac
    # Verifico che i container siano davvero partiti
    if [[ $cmd != app-stop ]] && ! app_running "$app"; then die "Nessun container di $app è in esecuzione"; fi ;;

  app-logs)
    need "$a1"; valid_app "$a1"; app="$a1"; app_exists "$app"
    compose "$app" logs --no-color --timestamps --tail "$(lines "$a2")" 2>&1 ;;

  app-del)
    need "$a1"; valid_app "$a1"; app="$a1"; app_exists "$app"; d="$(app_dir "$app")"
    if [[ $DATA == yes ]]; then
      ask_yes_no "Eliminare l'app $app con volumi e cartella $d?" n || exit 0
      compose "$app" down --remove-orphans --volumes 2>&1 | tail -n 20
      rm -rf --one-file-system "$d"
      ok "App $app eliminata con i suoi dati"
    else
      ask_yes_no "Eliminare i container dell'app $app (volumi e cartella restano)?" n || exit 0
      compose "$app" down --remove-orphans 2>&1 | tail -n 20
      keep="$APPS_DIR/.eliminate/$app-$(date +%Y%m%d-%H%M%S)"
      install -d -m 700 "$APPS_DIR/.eliminate"; mv "$d" "$keep"
      ok "App $app eliminata. Cartella spostata in $keep; volumi Docker conservati"
    fi ;;

  help|-h|--help) usage 0 ;;
  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
