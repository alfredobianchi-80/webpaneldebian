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
# Aggiornamento da file zip (i file di origine, cioè il contenuto di "source"):
#   upload-check <file.zip>   controlla lo zip e lo scompatta in un'area di prova
#   upload-summary            riepilogo dell'aggiornamento in attesa: versione,
#                             file nuovi o cambiati, script da rilanciare
#   upload-discard            scarta l'aggiornamento in attesa
#   source-apply [02 03 04 05 06]
#                             salva una copia della cartella di origine, ci copia
#                             i nuovi file, rilancia gli script indicati e alla
#                             fine aggiorna il pannello
#   Lo script 01 (SSH e firewall) non viene mai rilanciato in automatico.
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
UPD_DIR=/var/lib/server-setup-update
BACKUP_SRC_DIR=/var/backups/server-setup
# Script di installazione che si possono rilanciare, con il file che indica se il componente è installato
declare -A STEP_SCRIPT=([02]=02-web-stack.sh [03]=03-mail-server.sh [04]=04-ftp-server.sh [05]=05-docker.sh [06]=06-dns-server.sh)
declare -A STEP_MARK=([02]=/etc/apache2/sites-available/server-panel.conf [03]=/etc/postfix/mysql/virtual-domains.cf
                      [04]=/etc/pure-ftpd/db/mysql.conf [05]=/etc/apt/sources.list.d/docker.sources [06]=/etc/powerdns/pdns.d/gmysql.conf)
declare -A STEP_NAME=([02]="web, PHP e database" [03]="posta" [04]="FTP" [05]="Docker" [06]="DNS")
# Cartella dei nuovi file nell'area di prova (quella con panel/install-panel.sh)
staged_base() { cat "$UPD_DIR/base" 2>/dev/null || true; }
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

# Prima della 0.12.0 il pannello non conosce i gruppi: tornando indietro gli utenti con
# diritti limitati diventerebbero amministratori. Stampa il motivo se la versione non va bene.
downgrade_problem() {
  local new="$1" cli=/opt/server-panel/bin/panel-user.php list
  [[ -f "$cli" && -f /opt/server-panel/app/perms.php ]] || return 0
  if [[ "$new" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && dpkg --compare-versions "$new" ge 0.12.0; then return 0; fi
  list="$(cd / && runuser -u panel -- php "$cli" limited)" || { echo "impossibile leggere gli utenti del pannello: non installo una versione precedente alla 0.12.0"; return; }
  [[ -z "$list" ]] || echo "la versione $new non conosce i diritti limitati: questi utenti diventerebbero amministratori: $(xargs <<<"$list"). Eliminali prima di tornare indietro"
}

case "$cmd" in
  panel-source)
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    prob="$(source_problem "$src")"
    [[ -n "$prob" ]] || prob="$(downgrade_problem "$(cat "$src/panel/VERSION" 2>/dev/null || true)")"
    printf 'source\t%s\n' "${src:--}"
    printf 'source_version\t%s\n' "$(cat "$src/panel/VERSION" 2>/dev/null || echo -)"
    printf 'installed_version\t%s\n' "$(cat /opt/server-panel/VERSION 2>/dev/null || echo -)"
    printf 'problem\t%s\n' "${prob:--}" ;;

  panel-update)
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    prob="$(source_problem "$src")"
    [[ -n "$prob" ]] || prob="$(downgrade_problem "$(cat "$src/panel/VERSION" 2>/dev/null || true)")"
    [[ -z "$prob" ]] || die "Aggiornamento non possibile: $prob"
    info "Aggiornamento del pannello da $src (versione $(cat "$src/panel/VERSION" 2>/dev/null || echo ?))"
    # exec: install-panel.sh sovrascrive anche questo script in /opt/server-setup
    ASSUME_YES=yes exec bash "$src/panel/install-panel.sh" ;;

  upload-check)
    [[ $# -eq 1 && -f "$1" ]] || die "Indica il file zip"
    command -v unzip >/dev/null || die "Manca il comando unzip: apt install unzip"
    zip="$1"
    unzip -tq "$zip" >/dev/null 2>&1 || die "Il file non è uno zip valido"
    # Percorsi: niente assoluti, niente "..", niente collegamenti simbolici
    names="$(unzip -Z1 "$zip")"
    [[ -n "$names" ]] || die "Lo zip è vuoto"
    while IFS= read -r n; do
      [[ "$n" != /* && "/$n/" != */../* && "$n" != *\\* ]] || die "Percorso non ammesso nello zip: $n"
    done <<<"$names"
    if unzip -Z "$zip" | awk '$1 ~ /^l/ {found=1} END {exit !found}'; then die "Lo zip contiene collegamenti simbolici: non ammessi"; fi
    total="$(unzip -Zt "$zip" | awk '{for(i=1;i<=NF;i++) if($i=="bytes" && $(i-1) ~ /^[0-9]+$/){print $(i-1); exit}}')"
    [[ -z "$total" || "$total" -le 314572800 ]] || die "Lo zip scompattato supera i 300 MB"
    # Cartella con panel/install-panel.sh (lo zip può contenere "source/" o i file direttamente)
    inst="$(grep -E '(^|/)panel/install-panel\.sh$' <<<"$names" | awk '{print length, $0}' | sort -n | head -n1 | cut -d' ' -f2-)"
    [[ -n "$inst" ]] || die "Nello zip non c'è panel/install-panel.sh: comprimi la cartella source"
    sub="${inst%panel/install-panel.sh}"; sub="${sub%/}"
    grep -qxF "${sub:+$sub/}lib/common.sh" <<<"$names" || die "Nello zip manca lib/common.sh: comprimi la cartella source completa"
    rm -rf "${UPD_DIR:?}/staging"
    install -d -m 700 "$UPD_DIR" "$UPD_DIR/staging"
    unzip -q -o "$zip" -d "$UPD_DIR/staging" || die "Scompattazione non riuscita"
    base="$UPD_DIR/staging${sub:+/$sub}"
    # Mai la configurazione reale né file temporanei di Office
    rm -f "$base/config/server.conf"
    find "$base" -name '~$*' -delete
    chown -R root:root "$UPD_DIR/staging"; chmod -R go-w "$UPD_DIR/staging"
    echo "$base" >"$UPD_DIR/base"
    date '+%F %T' >"$UPD_DIR/received"
    ok "Zip controllato: versione $(cat "$base/panel/VERSION" 2>/dev/null || echo ?), in attesa di conferma" ;;

  upload-summary)
    # Righe: version <v>, installed <v>, received <data>, source <cartella>,
    #        problem <testo|->, file <new|changed> <percorso>, step <nn> <installato yes|no> <cambiato yes|no> <nome>
    base="$(staged_base)"
    [[ -n "$base" && -d "$base" ]] || exit 0
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    printf 'version\t%s\n' "$(cat "$base/panel/VERSION" 2>/dev/null || echo -)"
    printf 'installed\t%s\n' "$(cat /opt/server-panel/VERSION 2>/dev/null || echo -)"
    printf 'received\t%s\n' "$(cat "$UPD_DIR/received" 2>/dev/null || echo -)"
    printf 'source\t%s\n' "${src:--}"
    if [[ -z "$src" ]]; then prob="cartella di origine non registrata: lancia una volta install-panel.sh dalla cartella copiata sul server"
    else prob="$(source_problem "$src" | grep -v 'non appartiene a root o è modificabile da altri utenti: esegui' || true)"; fi
    [[ -n "$prob" ]] || prob="$(downgrade_problem "$(cat "$base/panel/VERSION" 2>/dev/null || true)")"
    printf 'problem\t%s\n' "${prob:--}"
    declare -A changed=()
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      if [[ -n "$src" && -f "$src/$f" ]]; then
        cmp -s "$base/$f" "$src/$f" && continue
        printf 'file\tchanged\t%s\n' "$f"
      else printf 'file\tnew\t%s\n' "$f"; fi
      changed[$f]=1
    done < <(cd "$base" && find . -type f | sed 's|^\./||' | sort)
    for k in 02 03 04 05 06; do
      printf 'step\t%s\t%s\t%s\t%s\n' "$k" "$([[ -f "${STEP_MARK[$k]}" ]] && echo yes || echo no)" \
        "$([[ -n "${changed[${STEP_SCRIPT[$k]}]:-}" ]] && echo yes || echo no)" "${STEP_NAME[$k]}"
    done ;;

  upload-discard)
    rm -rf "${UPD_DIR:?}/staging" "$UPD_DIR/base" "$UPD_DIR/received" "$UPD_DIR/upload.zip"
    ok "Aggiornamento in attesa scartato" ;;

  source-apply)
    base="$(staged_base)"
    [[ -n "$base" && -f "$base/panel/install-panel.sh" ]] || die "Nessun aggiornamento in attesa: carica prima lo zip"
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    [[ -n "$src" && -d "$src" ]] || die "Cartella di origine non registrata: lancia una volta install-panel.sh dalla cartella copiata sul server"
    # I file dentro la cartella vengono resi di root qui sotto; le cartelle superiori devono già essere sicure
    prob="$(source_problem "$src" | grep -v 'non appartiene a root o è modificabile da altri utenti: esegui' || true)"
    [[ -z "$prob" ]] || die "Cartella di origine non sicura: $prob"
    prob="$(downgrade_problem "$(cat "$base/panel/VERSION" 2>/dev/null || true)")"
    [[ -z "$prob" ]] || die "Aggiornamento non possibile: $prob"
    steps=()
    for k in "$@"; do
      [[ -n "${STEP_SCRIPT[$k]:-}" ]] || die "Script non ammesso: $k (solo 02 03 04 05 06)"
      [[ -f "${STEP_MARK[$k]}" ]] || die "Lo script ${STEP_SCRIPT[$k]} riguarda un componente non installato"
      steps+=("$k")
    done
    step "Copia di sicurezza della cartella di origine"
    install -d -m 700 "$BACKUP_SRC_DIR"
    bk="$BACKUP_SRC_DIR/source-$(date +%Y%m%d-%H%M%S).tar.gz"
    tar -czf "$bk" -C "$(dirname "$src")" "$(basename "$src")"
    chmod 600 "$bk"
    ok "Copia salvata in $bk"
    # Tiene le ultime 10 copie
    find "$BACKUP_SRC_DIR" -maxdepth 1 -name 'source-*.tar.gz' -printf '%T@ %p\n' | sort -rn | tail -n +11 | cut -d' ' -f2- | xargs -r rm -f
    step "Copia dei nuovi file in $src"
    cp -a "$base"/. "$src"/
    chown -R root:root "$src"; chmod -R go-w "$src"
    prob="$(source_problem "$src")"
    [[ -z "$prob" ]] || die "Cartella di origine non sicura: $prob"
    ok "File aggiornati (versione $(cat "$src/panel/VERSION" 2>/dev/null || echo ?)); config/server.conf non toccato"
    rm -rf "${UPD_DIR:?}/staging" "$UPD_DIR/base" "$UPD_DIR/received" "$UPD_DIR/upload.zip"
    for k in "${steps[@]}"; do
      step "Rilancio di ${STEP_SCRIPT[$k]} (${STEP_NAME[$k]})"
      ASSUME_YES=yes bash "$src/${STEP_SCRIPT[$k]}" || die "${STEP_SCRIPT[$k]} non è terminato correttamente: aggiornamento del pannello non eseguito"
    done
    step "Aggiornamento del pannello"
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
