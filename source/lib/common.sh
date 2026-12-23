#!/usr/bin/env bash
# =============================================================================
# lib/common.sh - Funzioni condivise da tutti gli script di configurazione
# =============================================================================
# Uso: source "$(dirname "$0")/lib/common.sh"

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[1]:-$0}")" && pwd)"
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG_FILE="${LOG_FILE:-/var/log/server-setup.log}"
BACKUP_DIR="${BACKUP_DIR:-/root/server-setup-backup}"

# ---------- Output ----------------------------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\e[31m'; C_GRN=$'\e[32m'; C_YLW=$'\e[33m'; C_BLU=$'\e[34m'; C_RST=$'\e[0m'
else
  C_RED=""; C_GRN=""; C_YLW=""; C_BLU=""; C_RST=""
fi

_log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$1" "$2" >>"$LOG_FILE" 2>/dev/null || true; }
info()  { echo "${C_BLU}[INFO]${C_RST} $*";  _log INFO "$*"; }
ok()    { echo "${C_GRN}[ OK ]${C_RST} $*";  _log OK "$*"; }
warn()  { echo "${C_YLW}[WARN]${C_RST} $*" >&2; _log WARN "$*"; }
die()   { echo "${C_RED}[ERR ]${C_RST} $*" >&2; _log ERROR "$*"; exit 1; }
step()  { echo; echo "${C_BLU}==> $*${C_RST}"; _log STEP "$*"; }

trap 'die "Errore alla riga $LINENO (comando: $BASH_COMMAND)"' ERR

# ---------- Controlli -------------------------------------------------------
require_root() {
  [[ $EUID -eq 0 ]] || die "Questo script va eseguito come root (usa sudo)."
}

require_debian() {
  [[ -r /etc/os-release ]] || die "/etc/os-release non trovato."
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ "${ID:-}" == "debian" ]] || die "Sistema non supportato: ${ID:-sconosciuto}. Serve Debian."
  DEBIAN_VERSION="${VERSION_ID:-0}"
  DEBIAN_CODENAME="${VERSION_CODENAME:-}"
  if [[ "$DEBIAN_VERSION" -lt 12 ]]; then
    die "Debian $DEBIAN_VERSION non supportata. Servono Debian 12 o 13."
  fi
  info "Rilevata Debian $DEBIAN_VERSION ($DEBIAN_CODENAME)"
}

# ---------- Configurazione --------------------------------------------------
# Carica config/server.conf (creato copiando server.conf.example)
load_config() {
  local conf="${SERVER_SETUP_CONFIG:-$BASE_DIR/config/server.conf}"
  if [[ ! -f "$conf" ]]; then
    die "File di configurazione mancante: $conf
       Copia config/server.conf.example in config/server.conf e personalizzalo."
  fi
  # ASSUME_YES già impostato a "yes" dall'esterno (pannello, altri script)
  # vale più di quello scritto in server.conf
  local assume="${ASSUME_YES:-}"
  # shellcheck disable=SC1090
  . "$conf"
  if [[ "$assume" == yes ]]; then ASSUME_YES=yes; fi
  # Il messaggio solo a terminale: gli elenchi letti da altri programmi restano puliti
  if [[ -t 1 ]]; then info "Configurazione caricata da $conf"; fi
}

# ---------- Pacchetti -------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
APT_UPDATED=0

apt_update() {
  if [[ $APT_UPDATED -eq 0 ]]; then
    info "Aggiornamento indice pacchetti..."
    apt-get update -qq
    APT_UPDATED=1
  fi
}

apt_install() {
  apt_update
  info "Installazione: $*"
  apt-get install -y -qq --no-install-recommends "$@" >/dev/null
}

is_installed() { [[ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null || true)" == "install ok installed" ]]; }

# ---------- File ------------------------------------------------------------
# Copia di sicurezza di un file prima di modificarlo
backup_file() {
  local f="$1"
  [[ -e "$f" ]] || return 0
  mkdir -p "$BACKUP_DIR"
  local name dest
  name="$(echo "$f" | sed 's#^/##; s#/#__#g')"
  dest="$BACKUP_DIR/$name.$(date +%Y%m%d-%H%M%S)"
  cp -a "$f" "$dest"
  info "Backup di $f -> $dest"
}

# ---------- Varie -----------------------------------------------------------
ask_yes_no() {
  # ask_yes_no "Domanda" [default y|n]
  local q="$1" def="${2:-n}" ans
  # Con ASSUME_YES="yes" risponde sempre sì, senza chiedere
  [[ "${ASSUME_YES:-no}" == "yes" ]] && return 0
  # Senza terminale non c'è nessuno a cui chiedere: meglio fermarsi con un
  # errore che uscire senza fare nulla e sembrare riusciti
  [[ -t 0 ]] || die "Conferma necessaria ($q): rilancia da terminale o con ASSUME_YES=yes"
  read -r -p "$q [$( [[ $def == y ]] && echo S/n || echo s/N )] " ans || true
  ans="${ans:-$def}"
  [[ "$ans" =~ ^[sSyY]$ ]]
}

is_yes() { [[ "${1,,}" =~ ^(yes|y|si|s|true|1)$ ]]; }

# Rimuove le regole ufw con il commento indicato. Da chiamare prima di aggiungerle
# di nuovo: così rilanciando uno script dopo aver cambiato porta o lista di IP non
# restano attive le vecchie regole (es. una "allow anywhere" o la porta precedente).
ufw_del_comment() {
  command -v ufw >/dev/null 2>&1 || return 0
  local comment="$1" n
  while :; do
    n="$(ufw status numbered 2>/dev/null | awk -v c="# $comment" '
          index($0, c) && match($0, /\[[ ]*[0-9]+\]/) {
            s = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", s); print s; exit }')"
    [[ -n "$n" ]] || break
    ufw --force delete "$n" >/dev/null 2>&1 || break
  done
}

# Nota: niente "tr </dev/urandom | head", con pipefail fallisce per SIGPIPE
random_password() {
  local n="${1:-24}" p=""
  while [[ ${#p} -lt $n ]]; do
    p+="$(head -c 64 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')"
  done
  echo "${p:0:$n}"
}

# Vero se l'indirizzo IP è configurato su un'interfaccia del server
ip_is_local() {
  local list
  list="$(ip -o addr show | awk '{split($4,a,"/"); print a[1]}')"
  [[ $'\n'"$list"$'\n' == *$'\n'"$1"$'\n'* ]]
}

primary_ip() { ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}'; }

# Salva credenziali generate in un file leggibile solo da root
save_secret() {
  local key="$1" value="$2" file="/root/.server-setup-secrets"
  touch "$file"; chmod 600 "$file"
  sed -i "/^${key}=/d" "$file"
  echo "${key}=${value}" >>"$file"
}
