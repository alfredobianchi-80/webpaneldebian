#!/usr/bin/env bash
# =============================================================================
# panel-admin.sh - Utenti del pannello: due fattori (MFA) e amministratori
# =============================================================================
# Uso: sudo bash panel-admin.sh <azione> [argomenti]
#
# Azioni:
#   mfa-status                stato di tutti gli utenti: app associata, codici di
#                             recupero rimasti, IP da cui il codice non serve
#   mfa-reset <utente>        toglie l'app associata e i codici di recupero e
#                             chiude le sessioni aperte dell'utente
#       --clear-ips           toglie anche gli IP da cui il codice non serve
#   users                     utenti con gruppi e autorizzazioni
#   make-admin <utente>       rende amministratore un utente esistente (serve se
#                             nessun amministratore riesce più a entrare)
#
# Dopo l'azzeramento la password non cambia: al prossimo accesso l'utente deve
# associare di nuovo un'app. Se l'account può essere stato violato, cambia prima
# la password:
#   sudo -u panel php /opt/server-panel/bin/panel-user.php passwd <utente>
# Chiede conferma; senza terminale serve ASSUME_YES=yes.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }

[[ $# -ge 1 ]] || usage 1
cmd="$1"; shift
if [[ "$cmd" == help || "$cmd" == --help ]]; then usage; fi
require_root
CLI=/opt/server-panel/bin/panel-user.php
[[ -f "$CLI" ]] || die "Pannello non installato: $CLI non trovato"
# Come utente panel: i file del database devono restare suoi
panel_user() { (cd / && runuser -u panel -- php "$CLI" "$@"); }

case "$cmd" in
  mfa-status)
    out="$(panel_user mfa-status)"
    head -n1 <<<"$out" | sed 's/^# //'
    { printf 'UTENTE\tAPP\tASSOCIATA IL (UTC)\tCODICI DI RECUPERO\tIP SENZA CODICE\n'; tail -n +2 <<<"$out"; } \
      | awk -F'\t' '{printf "%-20s %-14s %-20s %-19s %s\n", $1, $2, $3, $4, $5}' ;;

  mfa-reset)
    user=""; clear=""
    for a in "$@"; do
      case "$a" in
        --clear-ips) clear="--clear-ips" ;;
        -*) die "Opzione sconosciuta: $a" ;;
        *) [[ -z "$user" ]] || die "Indica un solo utente"; user="$a" ;;
      esac
    done
    [[ "$user" =~ ^[a-zA-Z0-9._-]{3,32}$ ]] || die "Indica l'utente: panel-admin.sh mfa-reset <utente>"
    panel_user list | cut -f1 | grep -xF -- "$user" >/dev/null || die "Utente $user non trovato"
    ask_yes_no "Azzerare l'app di autenticazione di $user${clear:+ e i suoi IP senza codice}?" || { info "Annullato"; exit 0; }
    panel_user mfa-reset "$user" ${clear:+"$clear"} >/dev/null
    ok "Associazione di $user azzerata, sessioni chiuse: al prossimo accesso dovrà associare un'app" ;;

  users)
    { printf 'UTENTE\tCREATO (UTC)\tULTIMO ACCESSO\tDIRITTI\n'; panel_user list; } | awk -F'\t' '{printf "%-20s %-20s %-20s %s\n", $1, $2, $3, $4}' ;;

  make-admin)
    user="${1:-}"
    [[ $# -eq 1 && "$user" =~ ^[a-zA-Z0-9._-]{3,32}$ ]] || die "Indica l'utente: panel-admin.sh make-admin <utente>"
    panel_user list | cut -f1 | grep -xF -- "$user" >/dev/null || die "Utente $user non trovato"
    ask_yes_no "Dare a $user il controllo completo del server dal pannello?" || { info "Annullato"; exit 0; }
    panel_user make-admin "$user" >/dev/null
    ok "$user è amministratore del pannello" ;;

  *) usage 1 ;;
esac
