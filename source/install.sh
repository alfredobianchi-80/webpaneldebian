#!/usr/bin/env bash
# =============================================================================
# install.sh - Prima installazione guidata del server
# =============================================================================
# Uso:  sudo bash install.sh                 (chiede tutto, poi installa)
#       sudo bash install.sh --config-only   (prepara solo config/server.conf)
#
# Chiede quali servizi installare e le impostazioni che servono a quei servizi,
# le salva in config/server.conf e lancia nell'ordine gli script già esistenti:
#   01-ssh-webmin.sh, 02-web-stack.sh, 03-mail-server.sh, 04-ftp-server.sh,
#   05-docker.sh, 06-dns-server.sh
# Se l'installazione si interrompe basta rilanciarlo: ripropone le risposte già
# date e i servizi mancanti. Si usa anche in seguito per aggiungere un servizio.
# Le impostazioni non richieste qui restano quelle di config/server.conf.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"

usage() { sed -n '5,14p' "$0" | sed 's/^# \{0,1\}//'; }

CONFIG_ONLY=no
for a in "$@"; do
  case "$a" in
    --config-only) CONFIG_ONLY=yes ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "Opzione sconosciuta: $a" ;;
  esac
done

require_root
require_debian
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
[[ -t 0 && -t 1 ]] || die "Serve un terminale: install.sh fa domande. Senza terminale prepara config/server.conf e lancia i singoli script."
[[ -d /run/systemd/system ]] || die "systemd non è in esecuzione: gli script gestiscono i servizi con systemctl"

CONF="${SERVER_SETUP_CONFIG:-$BASE/config/server.conf}"
EXAMPLE="$BASE/config/server.conf.example"
STATE=/etc/server-setup/install-state
SECRETS=/root/.server-setup-secrets

# ---------- Servizi ----------------------------------------------------------
SERVICES=(01 02 03 04 05 06)
declare -A SCRIPT=([01]=01-ssh-webmin.sh [02]=02-web-stack.sh [03]=03-mail-server.sh
                   [04]=04-ftp-server.sh [05]=05-docker.sh [06]=06-dns-server.sh)
declare -A NAME=([01]="Base e sicurezza" [02]="Web e pannello" [03]="Posta" [04]="FTP" [05]="Docker" [06]="DNS")
declare -A DESC=([01]="aggiornamenti, SSH, firewall, fail2ban, Webmin"
                 [02]="Apache, PHP, MariaDB, phpMyAdmin, pannello di gestione"
                 [03]="Postfix e Dovecot (IMAP, POP3, SMTP), DKIM"
                 [04]="Pure-FTPd con connessioni cifrate (FTPS)"
                 [05]="Docker Engine e Compose"
                 [06]="PowerDNS, server DNS dei propri domini")
# File che indica un servizio installato senza passare da install.sh
declare -A MARK=([01]=/etc/ssh/sshd_config.d/00-server-setup.conf
                 [02]=/etc/apache2/conf-enabled/letsencrypt-acme.conf
                 [03]=/etc/postfix/mysql/virtual-domains.cf [04]=/etc/pure-ftpd/db/mysql.conf
                 [05]=/etc/apt/sources.list.d/docker.sources [06]=/etc/powerdns/pdns.d/gmysql.conf)
declare -A SEL=()

# Stato di ogni servizio in $STATE: "todo" (scelto, non ancora completato) o "ok"
state_get() { sed -n "s/^$1=//p" "$STATE" 2>/dev/null || true; }
state_set() {
  install -d -m 755 "$(dirname "$STATE")"
  touch "$STATE"
  sed -i "/^$1=/d" "$STATE"
  echo "$1=$2" >>"$STATE"
}
is_done() {
  local s; s="$(state_get "$1")"
  [[ "$s" == ok || ( -z "$s" && -e "${MARK[$1]}" ) ]]
}
selected() { [[ "${SEL[$1]}" == yes ]]; }

# ---------- Domande ----------------------------------------------------------
# ask <variabile> <domanda> [controllo] [messaggio di errore]
# Propone il valore attuale della variabile, che si può correggere o cancellare.
ask() {
  local var="$1" q="$2" check="${3:-}" err="${4:-Valore non valido}" ans
  while :; do
    read -r -e -p "  $q: " -i "${!var:-}" ans || { echo; die "Interrotto: nessuna modifica fatta"; }
    ans="$(sed 's/^[[:space:]]*//; s/[[:space:]]*$//' <<<"$ans")"
    # Il file di configurazione viene letto da bash: niente caratteri speciali
    if [[ "$ans" == *[\"\$\`\\]* ]]; then warn "Caratteri non ammessi: \" \$ \` \\"; continue; fi
    if [[ -n "$check" ]] && ! "$check" "$ans"; then warn "$err"; continue; fi
    printf -v "$var" '%s' "$ans"
    return 0
  done
}

# yes_no <domanda> <y|n>  Non usa ask_yes_no: con ASSUME_YES risponderebbe da sola.
yes_no() {
  local ans hint
  hint="$([[ $2 == y ]] && echo S/n || echo s/N)"
  while :; do
    read -r -p "  $1 [$hint] " ans || { echo; die "Interrotto"; }
    case "${ans:-$2}" in
      [sSyY]|[sS][iIìÌ]) return 0 ;;
      [nN]|[nN][oO]) return 1 ;;
    esac
    warn "Rispondi s o n"
  done
}
# ask_flag <variabile> <domanda>  Salva "yes" o "no"; propone il valore attuale
ask_flag() {
  local def=n
  if is_yes "${!1:-no}"; then def=y; fi
  if yes_no "$2" "$def"; then printf -v "$1" yes; else printf -v "$1" no; fi
}

# ---------- Controlli dei valori ---------------------------------------------
v_fqdn()       { valid_domain "$1"; }
v_fqdn_list()  { local d; [[ -n "$1" ]] || return 1; for d in $1; do valid_domain "$d" || return 1; done; }
v_email()      { [[ "$1" =~ ^[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+$ ]] && valid_domain "${1#*@}"; }
v_email_opt()  { [[ -z "$1" ]] || v_email "$1"; }
v_user_opt()   { [[ -z "$1" || ( "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$1" != root ) ]]; }
v_tz()         { [[ "$1" =~ ^[A-Za-z0-9_+/-]+$ && ( ! -d /usr/share/zoneinfo || -f "/usr/share/zoneinfo/$1" ) ]]; }
v_alias()      { [[ "$1" =~ ^/[A-Za-z0-9._-]+$ ]]; }
v_php_list()   { local v; [[ -n "$1" ]] || return 1; for v in $1; do [[ "$v" =~ ^[78]\.[0-9]$ ]] || return 1; done; }
v_php_default(){ [[ "$1" != *" "* && " $PHP_VERSIONS " == *" $1 "* ]]; }
v_local_ip()   { [[ -n "$1" ]] && ip_is_local "$1"; }
v_ssh_port()   {
  [[ "$1" =~ ^[1-9][0-9]{0,4}$ && $1 -le 65535 ]] || return 1
  case " 21 25 53 80 110 143 443 465 587 993 995 3306 ${WEBMIN_PORT:-10000} ${PANEL_PORT:-8085} " in *" $1 "*) return 1 ;; esac
}
v_ipv4() {
  local o
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for o in "${BASH_REMATCH[@]:1}"; do (( 10#$o <= 255 )) || return 1; done
}
v_ipv4_opt()   { [[ -z "$1" ]] || v_ipv4 "$1"; }
v_net() {        # un IP o una rete, IPv4 o IPv6
  local ip="${1%%/*}" bits=""
  [[ "$1" == */* ]] && bits="${1#*/}"
  [[ "$1" != */* || "$bits" =~ ^[0-9]{1,3}$ ]] || return 1
  if v_ipv4 "$ip"; then [[ -z "$bits" ]] || (( 10#$bits <= 32 )); return; fi
  [[ "$ip" =~ ^[0-9a-fA-F:]+$ && "$ip" == *:*:* ]] && { [[ -z "$bits" ]] || (( 10#$bits <= 128 )); }
}
v_nets_opt()   { local n; for n in $1; do v_net "$n" || return 1; done; }
v_pubkey_opt() {
  [[ -z "$1" ]] && return 0
  [[ "$1" =~ ^(ssh-|ecdsa-|sk-) ]] || return 1
  if command -v ssh-keygen >/dev/null; then ssh-keygen -l -f /dev/stdin <<<"$1" >/dev/null 2>&1; fi
}

ip4_num() { local a b c d; IFS=. read -r a b c d <<<"$1"; echo $(( (10#$a << 24) + (10#$b << 16) + (10#$c << 8) + 10#$d )); }
# Vero se l'IP è compreso nell'elenco di IP e reti (per IPv6 solo se è scritto uguale)
ip_in_nets() {
  local ip="$1" n bits mask
  for n in $2; do
    [[ "$n" == "$ip" ]] && return 0
    if v_ipv4 "$ip" && v_ipv4 "${n%%/*}"; then
      bits=32; [[ "$n" == */* ]] && bits=$((10#${n#*/}))
      mask=$(( bits == 0 ? 0 : (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
      [[ $(( $(ip4_num "$ip") & mask )) -eq $(( $(ip4_num "${n%%/*}") & mask )) ]] && return 0
    fi
  done
  return 1
}
is_private_ip() { ip_in_nets "$1" "10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 127.0.0.0/8"; }

# IP da cui è collegato chi lancia lo script (sudo cancella SSH_CONNECTION: uso anche who)
client_ip() {
  local ip="${SSH_CONNECTION:-}"
  ip="${ip%% *}"
  [[ -n "$ip" ]] || ip="$(who -m 2>/dev/null | sed -n 's/.*(\([^)]*\)).*/\1/p')"
  if v_net "$ip"; then echo "$ip"; fi
}

# ---------- Configurazione ---------------------------------------------------
# conf_set <file> <CHIAVE>  Scrive il valore della variabile, conservando i commenti
conf_set() {
  local file="$1" key="$2" new
  new="$(K="$key" V="${!key}" awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; q = sprintf("%c", 39) }
    index($0, k "=") == 1 {
      rest = substr($0, length(k) + 2); c = substr(rest, 1, 1)
      if (c == "\"" || c == q) { rest = substr(rest, 2); i = index(rest, c); rest = i ? substr(rest, i + 1) : "" }
      else { sub(/^[^ \t#]*/, "", rest) }
      print k "=\"" v "\"" rest; done = 1; next
    }
    { print }
    END { if (!done) print k "=\"" v "\"" }' "$file")"
  printf '%s\n' "$new" >"$file"
}

# I valori di esempio (example.com) non vanno usati: li considero vuoti
no_example() { if [[ "${!1:-}" == *example.com* ]]; then printf -v "$1" ''; fi; }

# =============================================================================
cat <<TXT

  Prima installazione del server
  ------------------------------
  Scegli i servizi, rispondi alle domande e controlla il riepilogo.
  Prima della conferma finale non viene modificato nulla.
TXT

# ---------- Posizione degli script -------------------------------------------
# Il pannello si aggiorna da questa cartella solo se appartiene a root e nessun
# altro può modificarla (altrimenti chi può scriverci otterrebbe i diritti di root)
files_ok() { [[ -z "$(find "$BASE" \( ! -user root -o \( ! -type l -perm /022 \) \) -print -quit 2>/dev/null)" ]]; }
parents_ok() {
  local d="$BASE"
  while [[ "$d" != / ]]; do
    d="$(dirname "$d")"
    [[ "$(stat -c %u "$d")" == 0 && -z "$(find "$d" -maxdepth 0 -perm /022 ! -perm -1000)" ]] || return 1
  done
}
if ! parents_ok; then
  echo
  warn "La cartella $BASE si trova in un percorso modificabile da altri utenti: da qui il pannello non potrà aggiornarsi."
  if [[ -e /root/setup ]]; then
    warn "/root/setup esiste già: se contiene una copia degli script, lancia install.sh da lì."
    yes_no "Continuare comunque da $BASE?" n || die "Interrotto: nessuna modifica fatta"
  elif yes_no "Copiare gli script in /root/setup e continuare da lì? (consigliato)" y; then
    install -d -m 700 /root/setup
    cp -r "$BASE"/. /root/setup/
    chown -R root:root /root/setup; chmod -R go-w /root/setup
    ok "Script copiati in /root/setup"
    exec bash /root/setup/install.sh "$@"
  fi
elif ! files_ok; then
  echo
  warn "Alcuni file in $BASE sono modificabili da altri utenti: così il pannello non potrà aggiornarsi."
  if yes_no "Assegnarli a root e togliere agli altri il permesso di modifica? (consigliato)" y; then
    chown -R root:root "$BASE"; chmod -R go-w "$BASE"
    ok "Permessi di $BASE corretti"
  fi
fi

# ---------- Valori di partenza -----------------------------------------------
NEW_CONF=no
if [[ -f "$CONF" ]]; then
  bash -n "$CONF" 2>/dev/null || die "$CONF contiene errori: correggilo o rinominalo, poi rilancia"
  # shellcheck disable=SC1090
  . "$CONF"
  echo; info "Trovato $CONF: propongo i valori già impostati"
else
  [[ -f "$EXAMPLE" ]] || die "Manca $EXAMPLE: copia sul server tutta la cartella degli script"
  # shellcheck disable=SC1090
  . "$EXAMPLE"
  NEW_CONF=yes
  # La versione di PHP inclusa in questa Debian non richiede repository esterni
  PHP_VERSIONS="$(debian_native_php)"; PHP_VERSIONS="${PHP_VERSIONS:-8.4}"
  PHP_DEFAULT_VERSION="$PHP_VERSIONS"
fi
for k in SERVER_HOSTNAME MAIL_HOSTNAME FTP_HOSTNAME DNS_NS DNS_HOSTMASTER; do no_example "$k"; done

MY_IP="$(primary_ip || true)"
CLIENT_IP="$(client_ip || true)"

# ---------- Scelta dei servizi -----------------------------------------------
resume=no
for s in "${SERVICES[@]}"; do [[ "$(state_get "$s")" == todo ]] && resume=yes; done
for s in "${SERVICES[@]}"; do
  if [[ $resume == yes ]]; then SEL[$s]="$([[ "$(state_get "$s")" == todo ]] && echo yes || echo no)"
  elif is_done "$s"; then SEL[$s]=no
  else SEL[$s]="$([[ $s == 01 || $s == 02 ]] && echo yes || echo no)"; fi
done
if [[ $resume == yes ]]; then echo; info "Installazione precedente non completata: propongo i servizi mancanti"; fi

while :; do
  echo; echo "  Servizi da installare:"; echo
  for s in "${SERVICES[@]}"; do
    note=""; if is_done "$s"; then note="${C_GRN}(già installato)${C_RST}"; fi
    printf '   %s %d) %-17s %s %s\n' "$(selected "$s" && echo "[x]" || echo "[ ]")" "$((10#$s))" "${NAME[$s]}" "${DESC[$s]}" "$note"
  done
  echo
  read -r -p "  Numeri da cambiare (es. 3 4), t = tutti, q = esci, Invio = conferma: " ans || { echo; die "Interrotto"; }
  case "$ans" in
    q|Q) info "Nessuna modifica fatta"; exit 0 ;;
    t|T) for s in "${SERVICES[@]}"; do SEL[$s]=yes; done; continue ;;
    "")
      [[ " ${SEL[*]} " == *" yes "* ]] || { warn "Scegli almeno un servizio"; continue; }
      if ! selected 01 && ! is_done 01; then
        warn "Senza «${NAME[01]}» il firewall non viene attivato: i servizi installati saranno raggiungibili da tutti."
        yes_no "Continuare così?" n || continue
      fi
      break ;;
    *)
      for n in ${ans//,/ }; do
        if [[ "$n" =~ ^[1-6]$ ]]; then
          if selected "0$n"; then SEL[0$n]=no; else SEL[0$n]=yes; fi
        else warn "Scelta non valida: $n"; fi
      done ;;
  esac
done

# ---------- Impostazioni -----------------------------------------------------
echo
echo "  Ogni domanda propone un valore: premi Invio per accettarlo o correggilo."

KEYS=(SERVER_HOSTNAME MAIL_HOSTNAME FTP_HOSTNAME DNS_NS DNS_HOSTMASTER)
if [[ $NEW_CONF == yes ]]; then KEYS+=(PHP_VERSIONS PHP_DEFAULT_VERSION); fi

step "Nome del server"
if [[ -z "$SERVER_HOSTNAME" ]]; then
  h="$(hostname -f 2>/dev/null || hostname)"
  if valid_domain "$h"; then SERVER_HOSTNAME="$h"; fi
fi
while :; do
  ask SERVER_HOSTNAME "Nome completo del server (es. server.miodominio.it)" v_fqdn "Serve un nome completo di dominio, in minuscolo"
  # Con due sole parti (miodominio.it) il nome è già il dominio
  if [[ "$SERVER_HOSTNAME" == *.*.* ]]; then break; fi
  yes_no "«$SERVER_HOSTNAME» è il dominio stesso, di solito si usa un nome come server.$SERVER_HOSTNAME. Va bene così?" n && break
done
DOMAIN="$SERVER_HOSTNAME"
if [[ "$SERVER_HOSTNAME" == *.*.* ]]; then DOMAIN="${SERVER_HOSTNAME#*.}"; fi

if selected 01; then
  step "${NAME[01]}"
  KEYS+=(TIMEZONE ADMIN_USER ADMIN_SSH_PUBKEY SSH_PORT SSH_PASSWORD_AUTH INSTALL_WEBMIN ADMIN_ALLOWED_IPS)
  ask TIMEZONE "Fuso orario" v_tz "Fuso orario sconosciuto (es. Europe/Rome)"
  while :; do
    ask ADMIN_USER "Utente amministratore da creare (vuoto = nessuno)" v_user_opt "Nome non valido (minuscole, numeri, - e _; non root)"
    [[ -n "$ADMIN_USER" ]] && break
    # Root entra solo con una chiave (SSH_PERMIT_ROOT_LOGIN=prohibit-password)
    if [[ "${SSH_PERMIT_ROOT_LOGIN:-prohibit-password}" == yes || -s /root/.ssh/authorized_keys ]]; then break; fi
    warn "Root non potrà più entrare via SSH con la password: senza un altro utente resteresti chiuso fuori."
    yes_no "Hai già un altro utente con accesso SSH e sudo?" n && break
  done
  if [[ -n "$ADMIN_USER" ]]; then
    ask ADMIN_SSH_PUBKEY "Chiave SSH pubblica di $ADMIN_USER (facoltativa)" v_pubkey_opt "Non è una chiave pubblica: incolla il contenuto del file .pub"
  fi
  ask SSH_PORT "Porta SSH" v_ssh_port "Porta non valida o usata da un altro servizio"
  if [[ -n "$ADMIN_USER" && -n "$ADMIN_SSH_PUBKEY" ]]; then
    ask_flag SSH_PASSWORD_AUTH "Permettere l'accesso SSH anche con la password?"
  else SSH_PASSWORD_AUTH=yes; fi
  ask_flag INSTALL_WEBMIN "Installare Webmin?"
  [[ -z "$CLIENT_IP" ]] || echo "  Sei collegato da $CLIENT_IP."
  while :; do
    ask ADMIN_ALLOWED_IPS "IP o reti da cui amministrare il server, separati da spazio (vuoto = tutti)" v_nets_opt "Elenco non valido (es. 203.0.113.10 192.168.1.0/24)"
    [[ -n "$ADMIN_ALLOWED_IPS" && -n "$CLIENT_IP" ]] || break
    ip_in_nets "$CLIENT_IP" "$ADMIN_ALLOWED_IPS" && break
    warn "L'indirizzo da cui sei collegato ($CLIENT_IP) non è nell'elenco: potresti restare chiuso fuori."
    yes_no "Usare comunque questo elenco?" n && break
  done
fi

if selected 02; then
  step "${NAME[02]}"
  KEYS+=(PHP_VERSIONS PHP_DEFAULT_VERSION INSTALL_PHPMYADMIN INSTALL_PANEL)
  ask PHP_VERSIONS "Versioni di PHP, separate da spazio (inclusa in Debian: $(debian_native_php))" v_php_list "Scrivi le versioni come 8.4 8.3"
  if [[ "$PHP_VERSIONS" == *" "* ]]; then
    v_php_default "$PHP_DEFAULT_VERSION" || PHP_DEFAULT_VERSION="${PHP_VERSIONS%% *}"
    ask PHP_DEFAULT_VERSION "Versione predefinita" v_php_default "Scegli una tra: $PHP_VERSIONS"
  else PHP_DEFAULT_VERSION="$PHP_VERSIONS"; fi
  ask_flag INSTALL_PHPMYADMIN "Installare phpMyAdmin?"
  if is_yes "$INSTALL_PHPMYADMIN"; then
    KEYS+=(PHPMYADMIN_ALIAS)
    ask PHPMYADMIN_ALIAS "Percorso di phpMyAdmin (meglio se poco prevedibile)" v_alias "Scrivi un percorso come /phpmyadmin"
  fi
  ask_flag INSTALL_PANEL "Installare il pannello web di gestione?"
  if is_yes "$INSTALL_PANEL"; then
    KEYS+=(PANEL_IP PANEL_ALLOWED_IPS)
    echo "  Indirizzi di questo server: $(ip -o addr show scope global | awk '{split($4,a,"/"); print a[1]}' | xargs)"
    PANEL_IP="${PANEL_IP:-$MY_IP}"
    ask PANEL_IP "Indirizzo su cui risponde il pannello" v_local_ip "L'indirizzo non è configurato su questo server"
    PANEL_ALLOWED_IPS="${PANEL_ALLOWED_IPS:-${ADMIN_ALLOWED_IPS:-}}"
    if [[ -z "$PANEL_ALLOWED_IPS" && -n "$CLIENT_IP" ]]; then PANEL_ALLOWED_IPS="$CLIENT_IP"; fi
    ask PANEL_ALLOWED_IPS "IP o reti che possono aprirlo (vuoto = solo tramite tunnel SSH)" v_nets_opt "Elenco non valido (es. 203.0.113.10 192.168.1.0/24)"
    # Attraverso il tunnel la richiesta arriva dall'indirizzo del server stesso
    if [[ -z "$PANEL_ALLOWED_IPS" ]]; then PANEL_ALLOWED_IPS="127.0.0.1 ::1 $PANEL_IP"; fi
  fi
fi

if selected 02 || selected 03 || selected 04; then
  step "Certificati HTTPS"
  KEYS+=(LE_EMAIL)
  ask LE_EMAIL "Email per Let's Encrypt (vuoto = certificati autofirmati)" v_email_opt "Indirizzo email non valido"
fi
# ask_cert <variabile> <nome>
ask_cert() {
  KEYS+=("$1")
  if [[ -z "$LE_EMAIL" ]]; then printf -v "$1" no; return 0; fi
  ask_flag "$1" "Chiedere un certificato Let's Encrypt per $2? (il DNS deve già puntare qui)"
}

if selected 03; then
  step "${NAME[03]}"
  MAIL_HOSTNAME="${MAIL_HOSTNAME:-mail.$DOMAIN}"
  ask MAIL_HOSTNAME "Nome del server di posta" v_fqdn "Serve un nome completo di dominio, in minuscolo"
  ask_cert MAIL_SSL "$MAIL_HOSTNAME"
fi

if selected 04; then
  step "${NAME[04]}"
  KEYS+=(FTP_SFTP)
  FTP_HOSTNAME="${FTP_HOSTNAME:-ftp.$DOMAIN}"
  ask FTP_HOSTNAME "Nome del server FTP" v_fqdn "Serve un nome completo di dominio, in minuscolo"
  ask_cert FTP_SSL "$FTP_HOSTNAME"
  if [[ -n "$MY_IP" ]] && is_private_ip "$MY_IP"; then
    KEYS+=(FTP_PASSIVE_IP)
    echo "  Il server ha un indirizzo privato ($MY_IP)."
    ask FTP_PASSIVE_IP "IP pubblico, se si usa l'FTP da Internet (vuoto = solo rete locale)" v_ipv4_opt "Indirizzo IPv4 non valido"
  fi
  ask_flag FTP_SFTP "Permettere anche l'accesso SFTP con chiave pubblica?"
fi

if selected 06; then
  step "${NAME[06]}"
  KEYS+=(DNS_SECONDARY_IPS)
  DNS_NS="${DNS_NS:-ns1.$DOMAIN ns2.$DOMAIN}"
  ask DNS_NS "Nameserver, il primo è questo server" v_fqdn_list "Scrivi i nomi completi separati da spazio"
  DNS_HOSTMASTER="${DNS_HOSTMASTER:-hostmaster@$DOMAIN}"
  ask DNS_HOSTMASTER "Email del responsabile delle zone" v_email "Indirizzo email non valido"
  ask DNS_SECONDARY_IPS "IP dei DNS secondari (vuoto = nessuno)" v_nets_opt "Elenco di indirizzi non valido"
  if [[ -n "$MY_IP" ]] && is_private_ip "$MY_IP"; then
    KEYS+=(DNS_DEFAULT_IP)
    ask DNS_DEFAULT_IP "IP pubblico da scrivere nei nuovi record (vuoto = $MY_IP)" v_ipv4_opt "Indirizzo IPv4 non valido"
  fi
fi

# ---------- Riepilogo e conferma ---------------------------------------------
step "Riepilogo"
row() { printf '  %-22s %s\n' "$1" "$2"; }
echo
for s in "${SERVICES[@]}"; do if selected "$s"; then row "${NAME[$s]}" "${SCRIPT[$s]}"; fi; done
echo
row "Nome del server" "$SERVER_HOSTNAME"
if selected 01; then
  row "Amministratore" "${ADMIN_USER:-nessuno}$([[ -n "$ADMIN_USER" && -n "$ADMIN_SSH_PUBKEY" ]] && echo " (con chiave SSH)" || true)"
  row "SSH" "porta $SSH_PORT, accesso con password: $(is_yes "$SSH_PASSWORD_AUTH" && echo sì || echo no)"
  row "Webmin" "$(is_yes "$INSTALL_WEBMIN" && echo "porta ${WEBMIN_PORT:-10000}" || echo no)"
  row "Amministrazione da" "${ADMIN_ALLOWED_IPS:-qualsiasi indirizzo}"
fi
if selected 02; then
  row "PHP" "$PHP_VERSIONS (predefinito $PHP_DEFAULT_VERSION)"
  row "phpMyAdmin" "$(is_yes "$INSTALL_PHPMYADMIN" && echo "$PHPMYADMIN_ALIAS" || echo no)"
  row "Pannello" "$(is_yes "$INSTALL_PANEL" && echo "https://$PANEL_IP:${PANEL_PORT:-8085}, da $PANEL_ALLOWED_IPS" || echo no)"
fi
cert_txt() { is_yes "$1" && echo "Let's Encrypt" || echo "certificato autofirmato"; }
if selected 03; then row "Posta" "$MAIL_HOSTNAME, $(cert_txt "$MAIL_SSL")"; fi
if selected 04; then row "FTP" "$FTP_HOSTNAME, $(cert_txt "$FTP_SSL")"; fi
if selected 06; then row "Nameserver" "$DNS_NS"; fi
echo
if [[ $CONFIG_ONLY == yes ]]; then q="Salvare la configurazione in $CONF?"; else q="Salvare la configurazione e avviare l'installazione?"; fi
yes_no "$q" y || { info "Nessuna modifica fatta"; exit 0; }

# ---------- Salvataggio di server.conf ---------------------------------------
install -d -m 755 "$(dirname "$CONF")"
if [[ $NEW_CONF == yes ]]; then src="$EXAMPLE"; else backup_file "$CONF"; src="$CONF"; fi
tmp="$(mktemp "$CONF.XXXXXX")"
cat "$src" >"$tmp"
for k in "${KEYS[@]}"; do conf_set "$tmp" "$k"; done
bash -n "$tmp" || die "Configurazione non valida: vedi $tmp"
chmod 600 "$tmp"; mv -f "$tmp" "$CONF"
ok "Configurazione salvata in $CONF"
if [[ $CONFIG_ONLY == yes ]]; then
  info "Per installare rilancia: sudo bash $BASE/install.sh"
  exit 0
fi

# ---------- Installazione ----------------------------------------------------
for s in "${SERVICES[@]}"; do if selected "$s"; then state_set "$s" todo; fi; done
trap 'echo; warn "Interrotto. Per riprendere: sudo bash $BASE/install.sh"; exit 130' INT TERM

# Su un server appena avviato Debian può essere già al lavoro con i suoi aggiornamenti
# automatici, che bloccano apt: li fermo durante l'installazione e li riattivo alla fine
TIMERS=()
for t in apt-daily.timer apt-daily-upgrade.timer; do
  if systemctl is-active --quiet "$t"; then TIMERS+=("$t"); fi
done
if [[ ${#TIMERS[@]} -gt 0 ]]; then
  trap 'systemctl start "${TIMERS[@]}" 2>/dev/null || true' EXIT
  systemctl stop "${TIMERS[@]}"
fi
apt_busy() {
  local u
  for u in apt-daily.service apt-daily-upgrade.service; do
    case "$(systemctl show -p ActiveState --value "$u" 2>/dev/null)" in active|activating) return 0 ;; esac
  done
  return 1
}
if apt_busy; then
  info "Attendo la fine degli aggiornamenti automatici di Debian (al massimo 15 minuti)..."
  for ((i = 0; i < 180; i++)); do apt_busy || break; sleep 5; done
fi

DONE=(); FAILED=()
total=0; for s in "${SERVICES[@]}"; do if selected "$s"; then total=$((total + 1)); fi; done
n=0
for s in "${SERVICES[@]}"; do
  selected "$s" || continue
  n=$((n + 1))
  while :; do
    echo; echo "${C_GRN}######## $n di $total: ${NAME[$s]} (${SCRIPT[$s]}) ########${C_RST}"
    _log STEP "install.sh: ${SCRIPT[$s]}"
    if bash "$BASE/${SCRIPT[$s]}"; then state_set "$s" ok; DONE+=("$s"); break; fi
    warn "${SCRIPT[$s]} non è terminato correttamente (vedi il messaggio qui sopra e $LOG_FILE)"
    ans=""
    while [[ ! "$ans" =~ ^[rRsSiI]$ ]]; do
      read -r -p "  r = riprova, s = salta e continua, i = interrompi: " ans || ans=i
    done
    case "$ans" in
      [rR]) continue ;;
      [sS]) FAILED+=("$s"); break ;;
      *) info "Per riprendere: sudo bash $BASE/install.sh"; exit 1 ;;
    esac
  done
done

# Gli script 02, 04, 05 e 06 aggiornano già il pannello; dopo 01 e 03 da soli va
# aggiornato qui, perché usa una sua copia della configurazione
if [[ -f /etc/systemd/system/server-panel.service && ${#DONE[@]} -gt 0 && ! " ${DONE[*]} " =~ \ (02|04|05|06)\  ]]; then
  if bash "$BASE/panel/install-panel.sh" >/dev/null; then ok "Pannello aggiornato"
  else warn "Aggiornamento del pannello non riuscito: rilancia panel/install-panel.sh"; fi
fi

# ---------- Fine -------------------------------------------------------------
step "Installazione terminata"
echo
for s in "${DONE[@]}"; do row "${NAME[$s]}" "installato"; done
for s in "${FAILED[@]}"; do row "${NAME[$s]}" "NON completato"; done
ran() { [[ " ${DONE[*]} " == *" $1 "* ]]; }
echo
if ran 01; then
  row "SSH" "ssh -p $SSH_PORT ${ADMIN_USER:-root}@${MY_IP:-$SERVER_HOSTNAME}"
  if is_yes "$INSTALL_WEBMIN"; then row "Webmin" "https://${MY_IP:-$SERVER_HOSTNAME}:${WEBMIN_PORT:-10000}"; fi
fi
if ran 02 && is_yes "$INSTALL_PANEL"; then
  row "Pannello" "https://$PANEL_IP:${PANEL_PORT:-8085} (utente ${PANEL_ADMIN_USER:-admin})"
  if [[ "$PANEL_ALLOWED_IPS" == "127.0.0.1 ::1 $PANEL_IP" ]]; then
    row "" "dal tuo PC: ssh -p ${SSH_PORT:-22} -L ${PANEL_PORT:-8085}:$PANEL_IP:${PANEL_PORT:-8085} ${ADMIN_USER:-root}@${MY_IP:-$SERVER_HOSTNAME}"
    row "" "poi apri https://localhost:${PANEL_PORT:-8085}"
  fi
fi
row "Password generate" "$SECRETS (sudo cat $SECRETS)"
row "Registro" "$LOG_FILE"
if ran 01; then
  echo
  warn "Prima di chiudere questa sessione leggi la password di ${ADMIN_USER:-root} e prova l'accesso SSH da un secondo terminale."
fi
echo
if [[ ${#FAILED[@]} -gt 0 ]]; then
  warn "Per completare i servizi mancanti: sudo bash $BASE/install.sh"
  exit 1
fi
info "Per aggiungere altri servizi rilancia: sudo bash $BASE/install.sh"
