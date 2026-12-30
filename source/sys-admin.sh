#!/usr/bin/env bash
# =============================================================================
# sys-admin.sh - Operazioni di sistema usate dalla voce "Sistema" del pannello
# =============================================================================
# Uso: sudo ./sys-admin.sh <azione> [argomenti]
#
# Azioni:
#   overview                  sistema operativo, processore, data e ora, pacchetti da
#                             aggiornare (dagli elenchi di apt già scaricati)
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
#   mod-disable apache <modulo>
#                             disattiva un modulo Apache (non quelli necessari al
#                             server o ai siti)
#   apache-modules [--tsv]    moduli Apache installati: attivi o no, e perché non si
#                             possono cambiare (necessario, incompatibile, siti)
#   port-list [--tsv]         porte ammesse per i siti oltre a 80 e 443: protocollo, siti
#                             che le usano (la porta è aperta solo se un sito attivo la usa)
#   port-add <porta> http|https   ammette una porta
#   port-del <porta>          la toglie, se nessun sito la usa
#   php-params <X.Y>          parametri PHP dei siti: valore attuale e predefinito
#   php-params-set <X.Y> <nome>=<valore>...
#                             modifica i parametri (file 95-server-setup-custom.ini)
#   php-params-reset <X.Y>    torna ai valori predefiniti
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
# shellcheck source=lib/ports.sh
source "$BASE/lib/ports.sh"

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

# Pacchetti da aggiornare, dagli elenchi già scaricati (non si collega ai server).
# Righe: updates <n> <n di sicurezza>; pkg <nome> <installata> <nuova> <yes|no>
# La simulazione di apt richiede qualche secondo: il risultato vale finché non cambiano elenchi o pacchetti.
updates_list() {
  local cache=/run/server-setup-updates key out
  key="$({ stat -c '%n %Y' /var/lib/dpkg/status /var/lib/apt/lists /var/lib/apt/lists/*Release /etc/apt/preferences /etc/apt/preferences.d \
         /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null || true; } | sha256sum | cut -d' ' -f1)"
  if [[ -f "$cache" && "$(head -n1 "$cache")" == "$key" ]]; then tail -n +2 "$cache"; return; fi
  compgen -G '/var/lib/apt/lists/*Release' >/dev/null || { echo "updates_error"; return; }
  out="$(LC_ALL=C timeout 60 apt-get -s -o Debug::NoLocking=true dist-upgrade 2>/dev/null)" || { echo "updates_error"; return; }
  # Inst nome [installata] (nuova Origine:versione/suite [arch]); senza [installata] è un pacchetto nuovo
  out="$(awk '$1=="Inst" && $3 ~ /^\[/ {o=$3; v=$4; gsub(/[][]/,"",o); sub(/^\(/,"",v); s=($0 ~ /Debian-Security/ ? "yes" : "no")
      n++; if(s=="yes") c++; l=l "pkg\t" $2 "\t" o "\t" v "\t" s "\n"} END{printf "updates\t%d\t%d\n%s", n, c, l}' <<<"$out")"
  (umask 077; printf '%s\n%s\n' "$key" "$out" >"$cache.$$" && mv -f "$cache.$$" "$cache") || true
  printf '%s\n' "$out"
}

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

RE_VERSION='^[0-9]+\.[0-9]+\.[0-9]+$'
# Versione scritta in un file VERSION; vuota se il file manca o non contiene un numero di versione
read_version() { local v; v="$(cat "$1" 2>/dev/null || true)"; [[ ! "$v" =~ $RE_VERSION ]] || printf '%s\n' "$v"; }

# Stampa il motivo se la versione non si può installare. Prima della 0.12.0 il pannello non conosce
# i gruppi: tornando indietro gli utenti con diritti limitati diventerebbero amministratori.
version_problem() {
  local new="$1" cli=/opt/server-panel/bin/panel-user.php list
  [[ -n "$new" ]] || { echo "numero di versione mancante o non leggibile (file panel/VERSION)"; return; }
  [[ -f "$cli" && -f /opt/server-panel/app/perms.php ]] || return 0
  if dpkg --compare-versions "$new" ge 0.12.0; then return 0; fi
  list="$(cd / && runuser -u panel -- php "$cli" limited)" || { echo "impossibile leggere gli utenti del pannello: non installo una versione precedente alla 0.12.0"; return; }
  [[ -z "$list" ]] || echo "la versione $new non conosce i diritti limitati: questi utenti diventerebbero amministratori: $(xargs <<<"$list"). Eliminali prima di tornare indietro"
}

# ---------- Moduli Apache ----------------------------------------------------
# Senza questi non funzionano il pannello, i siti PHP o l'HTTPS: mai disattivati
APACHE_REQUIRED="mpm_event alias authn_core authz_core authz_host dir env headers http2 mime proxy proxy_fcgi rewrite setenvif socache_shmcb ssl"
# Con PHP-FPM si usa mpm_event: mod_php e gli altri mpm fermerebbero Apache
APACHE_INCOMPATIBLE='^(mpm_(prefork|worker|itk)|php[0-9.]*)$'

# Righe "modulo sito": moduli Apache che servono ai siti (configurazione, .htaccess, elenco richiesto)
apache_module_sites() {
  local m fq d h type name APACHE_LOADED
  APACHE_LOADED="$(apache_loaded)"; export APACHE_LOADED
  for m in "$SITES_META_DIR"/*.conf; do
    [[ -f "$m" ]] || continue
    fq="$(basename "$m" .conf)"; d="$(site_meta_get "$fq" DOMAIN)"; h="$(site_meta_get "$fq" HOST)"
    while IFS=$'\t' read -r type name _; do
      if [[ "$type" == Apache ]]; then echo "$name $fq"; fi
    done < <(bash "$BASE/site-ctl.sh" "$d" "$h" modules-check --tsv --only-apache 2>/dev/null || true)
  done
}

# apache_mod_change <a2enmod|a2dismod> <modulo>: applica, controlla che Apache resti
# attivo e altrimenti torna ai moduli di prima (senza Apache non c'è nemmeno il pannello)
apache_mod_change() {
  local before out m
  before="$(apache_enabled_mods)"
  if ! out="$("$1" -q "$2" 2>&1)"; then apache_mods_restore "$before"; die "Modulo $2 non modificato: $out"; fi
  if ! out="$(apache2ctl configtest 2>&1)"; then
    apache_mods_restore "$before"
    die "Con questa modifica la configurazione di Apache non è valida: modulo $2 non modificato. $(grep -v AH00558 <<<"$out" | head -n 3 | xargs -0)"
  fi
  # Alcuni errori compaiono solo all'avvio dei moduli, dopo il controllo della configurazione
  systemctl reload apache2 || true
  sleep 2
  if ! systemctl is-active --quiet apache2 || ! timeout 5 bash -c "</dev/tcp/127.0.0.1/80" 2>/dev/null; then
    apache_mods_restore "$before"
    systemctl reset-failed apache2 2>/dev/null || true
    systemctl restart apache2
    die "Apache non riparte con questa modifica: modulo $2 riportato com'era"
  fi
}
apache_enabled_mods() { local f; for f in /etc/apache2/mods-enabled/*.load; do basename "$f" .load; done | sort; }
apache_mods_restore() {
  local m now
  now="$(apache_enabled_mods)"
  for m in $(comm -13 <(echo "$1") <(echo "$now")); do a2dismod -q -f "$m" >/dev/null 2>&1 || true; done
  for m in $(comm -23 <(echo "$1") <(echo "$now")); do a2enmod -q "$m" >/dev/null 2>&1 || true; done
}

# ---------- Parametri PHP ----------------------------------------------------
# Valgono per tutti i siti con quella versione di PHP (il pannello ha valori propri)
PHP_PARAMS="memory_limit upload_max_filesize post_max_size max_execution_time max_input_time max_input_vars max_file_uploads session.gc_maxlifetime display_errors date.timezone"
PHP_CUSTOM_INI=95-server-setup-custom.ini

php_params_check_version() {
  [[ "$1" =~ ^[0-9]\.[0-9]+$ && -d "/etc/php/$1/fpm/conf.d" ]] || die "PHP $1 non installato"
}
php_bytes() {  # 64M -> byte
  local n="${1%[KMG]}"
  case "$1" in *K) echo $((n * 1024)) ;; *M) echo $((n * 1048576)) ;; *G) echo $((n * 1073741824)) ;; -1) echo 9223372036854775807 ;; *) echo "${n:-0}" ;; esac
}
php_params_dump() {  # php_params_dump <versione> <cartella dei .ini>: "nome<TAB>valore"
  # -i mostra "nome => valore locale => valore generale"
  PHP_INI_SCAN_DIR="$2" "php-fpm$1" -i 2>/dev/null | awk -F' => ' -v want=" $PHP_PARAMS " '
    index(want, " " $1 " ") && NF>=2 && !seen[$1]++ { v=$2; if (v=="no value") v=""; if ($1=="display_errors") v=(tolower(v) ~ /^(on|1|stdout|yes|true)$/ ? "On" : "Off"); print $1 "\t" v }'
}
php_params_read() {  # "nome<TAB>attuale<TAB>predefinito"
  local dir="/etc/php/$1/fpm/conf.d" tmp cur def k f
  tmp="$(mktemp -d)"
  for f in "$dir"/*.ini; do [[ "$(basename "$f")" == "$PHP_CUSTOM_INI" ]] || ln -s "$(readlink -f "$f")" "$tmp/$(basename "$f")"; done
  cur="$(php_params_dump "$1" "$dir")"; def="$(php_params_dump "$1" "$tmp")"
  rm -rf "$tmp"
  [[ -n "$cur" && -n "$def" ]] || die "Impossibile leggere i parametri di PHP $1"
  for k in $PHP_PARAMS; do
    printf '%s\t%s\t%s\n' "$k" "$(awk -F'\t' -v k="$k" '$1==k{print $2}' <<<"$cur")" "$(awk -F'\t' -v k="$k" '$1==k{print $2}' <<<"$def")"
  done
}
php_param_check() {  # php_param_check <nome> <valore>
  local min max
  case "$1" in
    memory_limit|upload_max_filesize|post_max_size)
      [[ "$2" =~ ^[1-9][0-9]{0,5}[MG]$ && $(php_bytes "$2") -le 8589934592 ]] || die "$1 non valido: $2 (es. 256M o 1G, al massimo 8G)"; return ;;
    max_execution_time)     min=0;  max=86400 ;;
    max_input_time)         min=-1; max=86400 ;;
    max_input_vars)         min=100; max=100000 ;;
    max_file_uploads)       min=1;  max=1000 ;;
    session.gc_maxlifetime) min=60; max=31536000 ;;
    display_errors) [[ "$2" =~ ^(On|Off)$ ]] || die "display_errors: On oppure Off"; return ;;
    date.timezone)  [[ "$2" =~ ^[A-Za-z]+(/[A-Za-z0-9_+-]+){0,2}$ && -f "/usr/share/zoneinfo/$2" ]] || die "Fuso orario non valido: $2 (es. Europe/Rome)"; return ;;
  esac
  [[ "$2" =~ ^(-1|0|[1-9][0-9]{0,8})$ && $2 -ge $min && $2 -le $max ]] || die "$1 non valido: $2 (da $min a $max)"
}
php_params_apply() {  # php_params_apply <versione> <nuovo file, vuoto = elimina>
  local dst="/etc/php/$1/fpm/conf.d/$PHP_CUSTOM_INI" old=""
  if [[ -f "$dst" ]]; then old="$(mktemp)"; cp "$dst" "$old"; fi
  if [[ -n "$2" ]]; then install -m 644 "$2" "$dst"; rm -f "$2"; else rm -f "$dst"; fi
  if ! "php-fpm$1" -t &>/dev/null || ! systemctl reload "php$1-fpm"; then
    if [[ -n "$old" ]]; then install -m 644 "$old" "$dst"; else rm -f "$dst"; fi
    systemctl reload-or-restart "php$1-fpm" || true
    die "PHP $1 non accetta questi valori: parametri riportati com'erano"
  fi
  [[ -z "$old" ]] || rm -f "$old"
}

case "$cmd" in
  overview)
    ( # shellcheck source=/dev/null
      . /etc/os-release; printf 'os\t%s\n' "${PRETTY_NAME:-Linux}" )
    printf 'os_version\t%s\n' "$(cat /etc/debian_version 2>/dev/null || true)"
    printf 'kernel\t%s\n' "$(uname -r)"
    printf 'arch\t%s\n' "$(uname -m)"
    LC_ALL=C lscpu 2>/dev/null | awk -F': *' '
      $1=="Model name" && !m {m=$2} $1 ~ /^ *Core\(s\) per (socket|cluster)$/ {c=$2} $1 ~ /^ *(Socket|Cluster)\(s\)$/ {s=$2} $1=="CPU(s)" {t=$2}
      END {printf "cpu\t%s\ncores\t%d\nthreads\t%d\n", m, (c*s ? c*s : t), t}' || true
    printf 'time\t%s\n' "$(date +%s)"
    printf 'offset\t%s\n' "$(date +%z)"
    printf 'tz\t%s\n' "$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || date +%Z)"
    printf 'ntp\t%s\n' "$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
    printf 'lists\t%s\n' "$({ stat -c %Y /var/lib/apt/lists /var/lib/apt/lists/partial /var/lib/apt/periodic/update-success-stamp 2>/dev/null || true; } | sort -n | tail -n1)"
    updates_list ;;

  panel-source)
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    prob="$(source_problem "$src")"
    [[ -n "$prob" ]] || prob="$(version_problem "$(read_version "$src/panel/VERSION")")"
    printf 'source\t%s\n' "${src:--}"
    printf 'source_version\t%s\n' "$(cat "$src/panel/VERSION" 2>/dev/null || echo -)"
    printf 'installed_version\t%s\n' "$(cat /opt/server-panel/VERSION 2>/dev/null || echo -)"
    printf 'problem\t%s\n' "${prob:--}" ;;

  panel-update)
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    prob="$(source_problem "$src")"
    [[ -n "$prob" ]] || prob="$(version_problem "$(read_version "$src/panel/VERSION")")"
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
    # Il numero di versione serve per il confronto con quella installata: senza, lo zip non è accettato
    pat="${sub:+$sub/}panel/VERSION"; pat="${pat//[/[[]}"   # unzip legge [ come carattere jolly
    new="$(unzip -p "$zip" "$pat" 2>/dev/null | head -c 64 | tr -d '\0' || true)"
    [[ "$new" =~ $RE_VERSION ]] || die "Nello zip manca il numero di versione (file panel/VERSION): comprimi la cartella source completa"
    rm -f "$UPD_DIR/base"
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
    ok "Zip controllato: versione $new, in attesa di conferma" ;;

  upload-summary)
    # Righe: version <v>, installed <v>, relation <newer|same|older|->, received <data>, source <cartella>,
    #        problem <testo|->, file <new|changed> <percorso>, step <nn> <installato yes|no> <cambiato yes|no> <nome>
    base="$(staged_base)"
    [[ -n "$base" && -d "$base" ]] || exit 0
    src="$(cat "$SOURCE_FILE" 2>/dev/null || true)"
    # Letta una volta sola: source-apply può cancellare l'area di prova mentre si prepara il riepilogo
    new="$(read_version "$base/panel/VERSION")"
    [[ -n "$new" || -n "$(staged_base)" ]] || exit 0
    cur="$(read_version /opt/server-panel/VERSION)"
    if [[ -z "$new" || -z "$cur" ]]; then rel=-
    elif dpkg --compare-versions "$new" gt "$cur"; then rel=newer
    elif dpkg --compare-versions "$new" lt "$cur"; then rel=older
    else rel=same; fi
    printf 'version\t%s\n' "${new:--}"
    printf 'installed\t%s\n' "${cur:--}"
    printf 'relation\t%s\n' "$rel"
    printf 'received\t%s\n' "$(cat "$UPD_DIR/received" 2>/dev/null || echo -)"
    printf 'source\t%s\n' "${src:--}"
    if [[ -z "$src" ]]; then prob="cartella di origine non registrata: lancia una volta install-panel.sh dalla cartella copiata sul server"
    else prob="$(source_problem "$src" | grep -v 'non appartiene a root o è modificabile da altri utenti: esegui' || true)"; fi
    [[ -n "$prob" ]] || prob="$(version_problem "$new")"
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
    prob="$(version_problem "$(read_version "$base/panel/VERSION")")"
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
    rm -f "$UPD_DIR/base"   # per primo: da qui il pannello non vede più uno zip in attesa
    rm -rf "${UPD_DIR:?}/staging" "$UPD_DIR/received" "$UPD_DIR/upload.zip"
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
    APACHE_LOADED="$(apache_loaded)"; export APACHE_LOADED   # letto una volta sola per tutti i siti
    for m in "$SITES_META_DIR"/*.conf; do
      [[ -f "$m" ]] || continue
      fq="$(basename "$m" .conf)"
      d="$(site_meta_get "$fq" DOMAIN)"; h="$(site_meta_get "$fq" HOST)"
      while IFS=$'\t' read -r type name state hint fix _; do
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
        [[ ! "$2" =~ $APACHE_INCOMPATIBLE ]] || die "Il modulo $2 non è compatibile con PHP-FPM e mpm_event, usati dal server"
        [[ ! -e "/etc/apache2/mods-enabled/$2.load" ]] || { info "Modulo Apache $2 già attivo"; exit 0; }
        apache_mod_change a2enmod "$2"
        ok "Modulo Apache $2 attivato" ;;
      *) usage 1 ;;
    esac ;;

  mod-disable)
    [[ $# -eq 2 && "$1" == apache && "$2" =~ ^[a-z0-9_]{1,40}$ ]] || usage 1
    [[ -e "/etc/apache2/mods-enabled/$2.load" ]] || { info "Modulo Apache $2 già disattivato"; exit 0; }
    [[ " $APACHE_REQUIRED " != *" $2 "* ]] || die "Il modulo $2 è necessario al server o al pannello: non si può disattivare"
    used="$(apache_module_sites | awk -v m="$2" '$1==m{print $2}' | sort -u | xargs)"
    [[ -z "$used" ]] || die "Il modulo $2 è necessario a: $used"
    apache_mod_change a2dismod "$2"
    ok "Modulo Apache $2 disattivato" ;;

  apache-modules)
    # Righe TSV: modulo, on|off, motivo del blocco (-, required, incompatible, sites), siti che lo usano
    tsv=no; [[ "${1:-}" == --tsv ]] && tsv=yes
    declare -A who=()
    while read -r m fq; do [[ -z "$m" ]] || who[$m]+="${who[$m]:+ }$fq"; done < <(apache_module_sites | sort -u)
    for f in /etc/apache2/mods-available/*.load; do
      [[ -f "$f" ]] || continue
      m="${f##*/}"; m="${m%.load}"; st=off; lock=-
      [[ -e "/etc/apache2/mods-enabled/$m.load" ]] && st=on
      if [[ "$m" =~ $APACHE_INCOMPATIBLE ]]; then lock=incompatible
      elif [[ " $APACHE_REQUIRED " == *" $m "* ]]; then lock=required
      elif [[ $st == on && -n "${who[$m]:-}" ]]; then lock=sites; fi
      if [[ $tsv == yes ]]; then printf '%s\t%s\t%s\t%s\n' "$m" "$st" "$lock" "${who[$m]:--}"
      else printf '%-22s %-4s %s\n' "$m" "$st" "$(case $lock in required) echo "necessario al server" ;; incompatible) echo "non compatibile" ;; sites) echo "usato da: ${who[$m]}" ;; esac)"; fi
    done ;;

  port-list)
    [[ $# -eq 0 || "$*" == --tsv ]] || usage 1
    used=" $(ports_used | xargs) "
    [[ "${1:-}" == --tsv || -n "$(ports_all)" ]] || info "Nessuna porta ammessa oltre a 80 e 443: aggiungila con port-add"
    while IFS=$'\t' read -r p proto; do
      sites="$(port_sites "$p" | xargs)"; open=no; [[ "$used" != *" $p "* ]] || open=yes
      if [[ "${1:-}" == --tsv ]]; then printf '%s\t%s\t%s\t%s\n' "$p" "$proto" "$open" "${sites:--}"
      else printf '%-6s %-6s %-8s %s\n' "$p" "$proto" "$([[ $open == yes ]] && echo aperta || echo chiusa)" "${sites:-nessun sito}"; fi
    done < <(ports_all) ;;

  port-add)
    [[ $# -eq 2 && "$2" =~ ^https?$ ]] || usage 1
    [[ -z "$(port_proto "$1")" ]] || die "La porta $1 è già ammessa"
    why="$(port_problem "$1")"
    [[ -z "$why" ]] || die "La porta $1 non si può usare: $why"
    install -d -m 755 /etc/server-setup
    { ports_all; printf '%s\t%s\n' "$1" "$2"; } | sort -n >"$WEB_PORTS_FILE.tmp"
    chmod 644 "$WEB_PORTS_FILE.tmp"; mv -f "$WEB_PORTS_FILE.tmp" "$WEB_PORTS_FILE"
    ok "Porta $1 (${2^^}) ammessa: si apre quando un sito la usa" ;;

  port-del)
    [[ $# -eq 1 && "$1" =~ ^[0-9]{1,5}$ ]] || usage 1
    [[ -n "$(port_proto "$1")" ]] || die "La porta $1 non è nell'elenco"
    sites="$(port_sites "$1" | xargs)"
    [[ -z "$sites" ]] || die "La porta $1 è usata da: $sites. Cambia prima la porta di questi siti"
    ports_all | awk -F'\t' -v p="$1" '$1 != p' >"$WEB_PORTS_FILE.tmp"
    chmod 644 "$WEB_PORTS_FILE.tmp"; mv -f "$WEB_PORTS_FILE.tmp" "$WEB_PORTS_FILE"
    ok "Porta $1 tolta dall'elenco" ;;

  php-params)
    # Righe TSV: nome, valore attuale, valore predefinito (senza le modifiche fatte qui)
    [[ $# -ge 1 && $# -le 2 ]] || usage 1
    php_params_check_version "$1"
    php_params_read "$1" ;;

  php-params-set)
    [[ $# -ge 2 ]] || usage 1
    ver="$1"; shift; php_params_check_version "$ver"
    declare -A cur=() def=()
    while IFS=$'\t' read -r k v d; do cur[$k]="$v"; def[$k]="$d"; done < <(php_params_read "$ver")
    for kv in "$@"; do
      k="${kv%%=*}"; v="${kv#*=}"
      [[ "$kv" == *=* && " $PHP_PARAMS " == *" $k "* ]] || die "Parametro non ammesso: $k"
      # Unità in maiuscolo solo per le dimensioni (il fuso orario distingue le maiuscole)
      case "$k" in memory_limit|upload_max_filesize|post_max_size) v="${v^^}" ;; esac
      # Un valore già presente resta com'è anche se fuori dai limiti del pannello
      [[ "$v" == "${cur[$k]}" ]] || php_param_check "$k" "$v"
      cur[$k]="$v"
    done
    [[ $(php_bytes "${cur[post_max_size]}") -ge $(php_bytes "${cur[upload_max_filesize]}") ]] \
      || die "post_max_size (${cur[post_max_size]}) deve essere almeno pari a upload_max_filesize (${cur[upload_max_filesize]})"
    [[ $(php_bytes "${cur[memory_limit]}") -ge 33554432 ]] || die "memory_limit deve essere almeno 32M"
    new="$(mktemp)"
    echo "; Generato da sys-admin.sh php-params-set (pannello: Sistema > Apache > Parametri PHP)" >"$new"
    for k in $PHP_PARAMS; do
      # Solo i valori diversi dai predefiniti, così gli altri seguono server.conf
      [[ "${cur[$k]}" == "${def[$k]}" ]] || printf '%s = %s\n' "$k" "${cur[$k]}" >>"$new"
    done
    php_params_apply "$ver" "$new"
    ok "Parametri di PHP $ver salvati" ;;

  php-params-reset)
    [[ $# -eq 1 ]] || usage 1
    php_params_check_version "$1"
    php_params_apply "$1" ""
    ok "PHP $1: parametri riportati ai valori predefiniti" ;;

  *) usage 1 ;;
esac
