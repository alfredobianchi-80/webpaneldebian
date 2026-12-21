#!/usr/bin/env bash
# =============================================================================
# sys-admin.sh - Operazioni di sistema usate dalla voce "Sistema" del pannello
# =============================================================================
# Uso: sudo ./sys-admin.sh <azione> [argomenti]
#
# Azioni:
#   panel-source              cartella da cui è stato installato il pannello,
#                             versione disponibile e se si può aggiornare da lì
#   panel-update              aggiorna il pannello rilanciando
#                             <cartella>/panel/install-panel.sh
#   modules-missing [--tsv]   moduli PHP/Apache richiesti dai siti e mancanti,
#                             con i siti che li richiedono
#   pkg-install <pacchetto>...  installa pacchetti di moduli PHP o Apache
#                             (phpX.Y-<nome>, libapache2-mod-<nome>) e
#                             ricarica PHP-FPM e Apache
#   mod-enable php <X.Y> <modulo> | mod-enable apache <modulo>
#                             attiva un modulo già installato
#
# La cartella del pannello è quella da cui è stato lanciato install-panel.sh
# (salvata in /etc/server-setup/panel-source). Per sicurezza deve appartenere a
# root e non essere modificabile da altri utenti.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

require_root
load_config
[[ $# -ge 1 ]] || usage 1
cmd="$1"; shift

SOURCE_FILE=/etc/server-setup/panel-source
RE_PKG='^(php[0-9]\.[0-9]+-[a-z0-9][a-z0-9.+-]{0,40}|libapache2-mod-[a-z0-9][a-z0-9.+-]{0,40})$'

# Controlla la cartella sorgente: stampa il motivo se non è utilizzabile
source_problem() {
  local src="$1" bad
  [[ -n "$src" ]] || { echo "cartella di installazione non registrata: lancia una volta install-panel.sh dalla cartella copiata sul server"; return; }
  [[ -f "$src/panel/install-panel.sh" ]] || { echo "in $src manca panel/install-panel.sh"; return; }
  bad="$(find "$src" \( ! -user root -o \( ! -type l -perm /022 \) \) -print -quit 2>/dev/null)"
  if [[ -n "$bad" ]]; then
    echo "$bad non appartiene a root o è modificabile da altri utenti: esegui chown -R root:root $src && chmod -R go-w $src"
    return
  fi
  # Anche le cartelle superiori non devono essere modificabili da altri
  local d="$src"
  while [[ "$d" != / ]]; do
    d="$(dirname "$d")"
    if [[ "$(stat -c %u "$d")" != 0 || -n "$(find "$d" -maxdepth 0 -perm /022 ! -perm -1000)" ]]; then
      echo "la cartella $d non appartiene a root o è modificabile da altri utenti"
      return
    fi
  done
}

case "$cmd" in
  panel-source)
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    prob="$(source_problem "$src")"
    printf 'source\t%s\n' "${src:--}"
    printf 'source_version\t%s\n' "$(cat "$src/panel/VERSION" 2>/dev/null || echo -)"
    printf 'installed_version\t%s\n' "$(cat /opt/server-panel/VERSION 2>/dev/null || echo -)"
    printf 'problem\t%s\n' "${prob:--}" ;;

  panel-update)
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    prob="$(source_problem "$src")"
    [[ -z "$prob" ]] || die "Aggiornamento non possibile: $prob"
    info "Aggiornamento del pannello da $src (versione $(cat "$src/panel/VERSION" 2>/dev/null || echo ?))"
    # exec: install-panel.sh sovrascrive anche questo script in /opt/server-setup
    ASSUME_YES=yes exec bash "$src/panel/install-panel.sh" ;;

  modules-missing)
    tsv=no; [[ "${1:-}" == --tsv ]] && tsv=yes
    declare -A sites=() rows=()
    keys=()
    for m in "$SITES_META_DIR"/*.conf; do
      [[ -f "$m" ]] || continue
      fq="$(basename "$m" .conf)"
      [[ -n "$(site_meta_get "$fq" MODULES_PHP)$(site_meta_get "$fq" MODULES_APACHE)" ]] || continue
      d="$(site_meta_get "$fq" DOMAIN)"; h="$(site_meta_get "$fq" HOST)"
      while IFS=$'\t' read -r type name state hint fix; do
        [[ -n "$type" && "$state" != ok ]] || continue
        # Stesso rimedio = stesso modulo (es. pdo_mysql e mysqli -> php8.4-mysql)
        if [[ "$fix" != - ]]; then k="$type|$fix"; else k="$type|${name,,}|$state"; fi
        if [[ -z "${rows[$k]:-}" ]]; then keys+=("$k"); rows[$k]="$type"$'\t'"$name"$'\t'"$state"$'\t'"$hint"$'\t'"$fix"; sites[$k]="$fq"
        else sites[$k]+=" $fq"; fi
      done < <(bash "$BASE/site-ctl.sh" "$d" "$h" modules-check --tsv 2>/dev/null || true)
    done
    if [[ ${#keys[@]} -eq 0 ]]; then
      [[ $tsv == yes ]] || ok "Nessun modulo mancante"
      exit 0
    fi
    for k in "${keys[@]}"; do
      if [[ $tsv == yes ]]; then printf '%s\t%s\n' "${rows[$k]}" "${sites[$k]}"
      else
        IFS=$'\t' read -r type name state hint fix <<<"${rows[$k]}"
        case "$state" in disabled) st="presente ma non attivo" ;; nophp) st="il sito non usa PHP" ;; *) st="mancante" ;; esac
        warn "$type $name: $st - siti: ${sites[$k]}${hint:+ - $hint}"
      fi
    done ;;

  pkg-install)
    [[ $# -ge 1 && $# -le 30 ]] || die "Indica da 1 a 30 pacchetti"
    for p in "$@"; do [[ "$p" =~ $RE_PKG ]] || die "Pacchetto non ammesso: $p (solo phpX.Y-<nome> o libapache2-mod-<nome>)"; done
    export DEBIAN_FRONTEND=noninteractive
    info "Aggiornamento dell'elenco dei pacchetti"
    apt-get update -q
    for p in "$@"; do apt-cache show "$p" &>/dev/null || die "Pacchetto inesistente: $p"; done
    info "Installazione: $*"
    apt-get install -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
    for v in $(php_installed_versions); do
      systemctl is-active --quiet "php$v-fpm" && systemctl reload "php$v-fpm"
    done
    if systemctl is-active --quiet server-panel; then systemctl reload server-panel; fi
    reload_apache
    ok "Pacchetti installati: $*" ;;

  mod-enable)
    case "${1:-}" in
      php)
        [[ $# -eq 3 && "$2" =~ ^[0-9]\.[0-9]+$ && "$3" =~ ^[a-z0-9_]{1,40}$ ]] || usage 1
        [[ -f "/etc/php/$2/mods-available/$3.ini" ]] || die "Modulo PHP $3 non installato per PHP $2"
        phpenmod -v "$2" "$3"
        systemctl reload "php$2-fpm"
        ok "Modulo PHP $3 attivato per PHP $2" ;;
      apache)
        [[ $# -eq 2 && "$2" =~ ^[a-z0-9_]{1,40}$ ]] || usage 1
        [[ -f "/etc/apache2/mods-available/$2.load" ]] || die "Modulo Apache $2 non installato"
        a2enmod -q "$2" >/dev/null
        apache2ctl configtest &>/dev/null || { a2dismod -q "$2" >/dev/null; die "Con il modulo $2 la configurazione di Apache non è valida: modulo non attivato"; }
        reload_apache
        ok "Modulo Apache $2 attivato" ;;
      *) usage 1 ;;
    esac ;;

  *) usage 1 ;;
esac
