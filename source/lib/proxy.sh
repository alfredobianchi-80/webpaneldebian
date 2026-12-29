#!/usr/bin/env bash
# =============================================================================
# lib/proxy.sh - Siti che inoltrano le richieste a uno o più server collegati
# =============================================================================
# Tipi di sito (KIND nei dati del sito):
#   web       sito normale (httpdocs, PHP)
#   port      inoltro a una porta locale (127.0.0.1)
#   reverse   un server interno
#   balancer  più server, tutti al lavoro
#   failover  più server in ordine: si usa il primo raggiungibile
#
# Server e regole di reverse, balancer e failover stanno in <fqdn>.proxy, accanto ai
# dati del sito. Una voce per riga, campi separati da tabulazione:
#   server  <http[s]://host[:porta][/percorso]>  <peso 1-100>
#   host    <site|server>        nome inviato al server: quello del sito o il suo
#   tls     <verify|pin>         certificati https: autorità riconosciuta o impronta accettata
#   pin     <https://host:porta> <impronta SHA-256, 64 cifre>
#   check   <percorso|->  <secondi>   controllo periodico; - = solo collegamento
#   sticky  <yes|no>             ogni visitatore resta sullo stesso server (balancer)
#   public  <yes|no>             ammessi server con indirizzo pubblico
#   rule    <rewrite|301|302>  <da>  <a>   "*" in fondo = il resto del percorso
#
# Nessun valore arriva ad Apache senza passare da spec_load e spec_validate.
# Richiede lib/common.sh e lib/web.sh.

PROXY_MAX_SERVERS=20
PROXY_MAX_RULES=50
PROXY_STATUS_PATH="/.server-setup-status"
STATUS_KEY_FILE="/etc/server-setup/status.key"

site_spec_file() { echo "$SITES_META_DIR/$1.proxy"; }
site_ca_file()   { echo "$SITES_META_DIR/$1.ca.pem"; }

# Tipo del sito; i siti creati prima della 0.16.0 non hanno KIND
site_kind() {
  local k; k="$(site_meta_get "$1" KIND)"
  if [[ -z "$k" ]]; then
    if [[ -n "$(site_meta_get "$1" PROXY)" ]]; then k=port; else k=web; fi
  fi
  echo "$k"
}
kind_is_proxy() { [[ "$1" =~ ^(reverse|balancer|failover)$ ]]; }
kind_title() {
  case "$1" in
    web) echo "Sito WEB" ;; port) echo "Inoltro Porta" ;; reverse) echo "Proxy: reverse" ;;
    balancer) echo "Proxy: Balancer" ;; failover) echo "Proxy: FailOver" ;;
  esac
}

# ---------- Lettura e controllo ----------------------------------------------
# spec_load <file>: riempie le variabili P_*; si ferma su una riga sconosciuta
spec_load() {
  local k a b c rest
  P_URLS=(); P_WEIGHTS=(); P_RULES=(); declare -gA P_PINS=()
  P_HOST=site; P_TLS=verify; P_CHECK=-; P_INTERVAL=10; P_STICKY=yes; P_PUBLIC=no
  while IFS=$'\t' read -r k a b c rest || [[ -n "$k" ]]; do
    [[ -n "$k" && "$k" != \#* ]] || continue
    [[ -z "${rest:-}" ]] || die "Impostazioni del proxy non valide: troppi campi in \"$k\""
    case "$k" in
      server) P_URLS+=("${a%/}"); P_WEIGHTS+=("${b:-1}") ;;
      host)   P_HOST="$a" ;;
      tls)    P_TLS="$a" ;;
      pin)    P_PINS["$a"]="$(tr -d ':' <<<"${b,,}")" ;;
      check)  P_CHECK="${a:--}"; P_INTERVAL="${b:-10}" ;;
      sticky) P_STICKY="$a" ;;
      public) P_PUBLIC="$a" ;;
      rule)   P_RULES+=("$a"$'\t'"$b"$'\t'"$c") ;;
      *) die "Impostazioni del proxy non valide: voce \"$k\" sconosciuta" ;;
    esac
  done <"$1"
}
spec_print() {
  local i u
  echo "# Generato da add-site.sh - non modificare a mano"
  for i in "${!P_URLS[@]}"; do printf 'server\t%s\t%s\n' "${P_URLS[$i]}" "${P_WEIGHTS[$i]}"; done
  printf 'host\t%s\ntls\t%s\n' "$P_HOST" "$P_TLS"
  for u in "${!P_PINS[@]}"; do printf 'pin\t%s\t%s\n' "$u" "${P_PINS[$u]}"; done | sort
  printf 'check\t%s\t%s\nsticky\t%s\npublic\t%s\n' "$P_CHECK" "$P_INTERVAL" "$P_STICKY" "$P_PUBLIC"
  for i in "${!P_RULES[@]}"; do printf 'rule\t%s\n' "${P_RULES[$i]}"; done
}

# url_split <url>: U_SCHEME U_HOST (senza parentesi) U_PORT U_PATH U_ORIGIN; 1 se non valido
url_split() {
  local re='^(https?)://(\[[0-9a-fA-F:.]+\]|[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?)(:([0-9]{1,5}))?(/[A-Za-z0-9._~/-]*)?$'
  [[ ${#1} -le 250 && "$1" =~ $re ]] || return 1
  U_SCHEME="${BASH_REMATCH[1]}"; U_HOST="${BASH_REMATCH[2],,}"; U_PORT="${BASH_REMATCH[5]}"; U_PATH="${BASH_REMATCH[6]%/}"
  [[ "$U_HOST" != *..* && "/$U_PATH/" != */../* && "/$U_PATH/" != */./* ]] || return 1
  if [[ -z "$U_PORT" ]]; then if [[ $U_SCHEME == https ]]; then U_PORT=443; else U_PORT=80; fi; fi
  U_PORT=$((10#$U_PORT)); (( U_PORT >= 1 && U_PORT <= 65535 )) || return 1
  U_ORIGIN="$U_SCHEME://$U_HOST:$U_PORT"
  U_HOST="${U_HOST#[}"; U_HOST="${U_HOST%]}"
}

# ip_class <ip>: local (questo server o indirizzi riservati), private, public
ip_class() {
  local ip="${1,,}"; ip="${ip%%%*}"
  [[ "$ip" == ::ffff:*.* ]] && ip="${ip#::ffff:}"
  if ip_is_local "$ip"; then echo local; return; fi
  case "$ip" in
    0.*|127.*|169.254.*|22[4-9].*|23[0-9].*|24[0-9].*|25[0-5].*) echo local ;;
    ::|::1|::ffff:*|64:ff9b:*|fe[89ab]?:*|ff??:*) echo local ;;
    10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) echo private ;;
    100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) echo private ;;
    f[cd]??:*) echo private ;;
    *) echo public ;;
  esac
}

# server_check <url>: il server collegato non può essere questo server né un indirizzo riservato
server_check() {
  local ips ip
  url_split "$1" || die "Indirizzo del server non valido: $1 (es. http://192.168.1.20:8080)"
  # getent riporta alla forma normale anche indirizzi scritti in altro modo (es. 2130706433)
  ips="$({ timeout 10 getent ahosts "$U_HOST" || true; } | awk '{print $1}' | sort -u)"
  [[ -n "$ips" || "$U_HOST" != *:* ]] || ips="$U_HOST"   # IPv6 su un server senza IPv6
  [[ -n "$ips" ]] || die "Il nome $U_HOST non si trova nel DNS: controllalo o usa l'indirizzo IP"
  for ip in $ips; do
    case "$(ip_class "$ip")" in
      local)  die "$1 porta a questo stesso server o a un indirizzo riservato ($ip). Per un'app di questo server usa il tipo «Inoltro Porta»" ;;
      public) [[ $P_PUBLIC == yes ]] || die "$1 ha un indirizzo pubblico ($ip): conferma che va bene (dal pannello la casella, da terminale --allow-public)" ;;
    esac
  done
}

# local_port_check <porta>: la porta locale non può essere di Apache (il sito richiamerebbe sé stesso)
local_port_check() {
  local l
  [[ "$1" != 80 && "$1" != 443 ]] || die "La porta $1 è di Apache: il sito richiamerebbe sé stesso"
  [[ -z "$(port_proto "$1")" ]] || die "La porta $1 è riservata ai siti di Apache (Sistema, scheda Apache)"
  l="$(ss -Hltnp "sport = :$1" 2>/dev/null | awk '/"apache2"/{print $4}')"
  ! grep -qE '^(\*|0\.0\.0\.0|\[::\]|127\.0\.0\.1):' <<<"$l" || die "La porta $1 è di Apache: il sito richiamerebbe sé stesso"
}

RE_RULE_PATH='^/[A-Za-z0-9._~@+,=/-]*\*?$'
RE_RULE_PATHQ='^/[A-Za-z0-9._~@+,=/?&-]*\*?$'
RE_RULE_URL='^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?/[A-Za-z0-9._~@+,=/?&-]*\*?$'
rule_check() {  # rule_check <azione> <da> <a>
  local what="Regola «$2 → $3»"
  [[ "$1" =~ ^(rewrite|301|302)$ ]] || die "$what: azione non valida"
  [[ ${#2} -le 300 && ${#3} -le 300 ]] || die "$what: percorso troppo lungo"
  [[ "$2" =~ $RE_RULE_PATH ]] || die "$what: «da» è un percorso che inizia con / (lettere, numeri e . _ ~ @ + , = -), con * solo in fondo"
  if [[ "$1" == rewrite ]]; then [[ "$3" =~ $RE_RULE_PATH ]] || die "$what: «a» è un percorso che inizia con /, con * solo in fondo"
  else [[ "$3" =~ $RE_RULE_PATHQ || "$3" =~ $RE_RULE_URL ]] || die "$what: «a» è un percorso o un indirizzo http(s) completo, con * solo in fondo"; fi
  [[ "/$2/" != */../* && "/$3/" != */../* ]] || die "$what: «..» non è ammesso"
  # L'asterisco solo dopo una barra: "https://sito.it*" porterebbe a sito.it.altro.com
  [[ "$2" != *\* || "$2" == */\* ]] && [[ "$3" != *\* || "$3" == */\* ]] || die "$what: * va scritto dopo una barra, es. /vecchio/*"
  [[ "$3" != *\* || "$2" == *\* ]] || die "$what: * in «a» richiede * anche in «da»"
  if [[ "$1" != rewrite && "$2" == "$3" ]]; then die "$what: il percorso rimanda a sé stesso"; fi
  if [[ "$1" != rewrite && "$2" == *\* && "$3" == /* && "$3" == "${2%\*}"* ]]; then die "$what: il reindirizzamento si ripeterebbe all'infinito"; fi
}

# spec_validate <tipo>: controlla quanto letto da spec_load
spec_validate() {
  local kind="$1" i u a f t; local -A seen=()
  [[ ${#P_URLS[@]} -ge 1 ]] || die "Indica almeno un server collegato"
  [[ ${#P_URLS[@]} -le $PROXY_MAX_SERVERS ]] || die "Troppi server collegati (massimo $PROXY_MAX_SERVERS)"
  if [[ $kind == reverse && ${#P_URLS[@]} -ne 1 ]]; then die "Il tipo «Proxy: reverse» ha un solo server: per più server usa Balancer o FailOver"; fi
  if [[ $kind == failover && ${#P_URLS[@]} -lt 2 ]]; then die "Il tipo «Proxy: FailOver» richiede almeno due server"; fi
  [[ "$P_HOST" =~ ^(site|server)$ ]] || die "Nome inviato al server non valido: $P_HOST"
  [[ "$P_TLS" =~ ^(verify|pin)$ ]]   || die "Controllo dei certificati non valido: $P_TLS"
  [[ "$P_STICKY" =~ ^(yes|no)$ && "$P_PUBLIC" =~ ^(yes|no)$ ]] || die "Impostazioni del proxy non valide"
  [[ "$P_INTERVAL" =~ ^[0-9]{1,3}$ ]] && (( 10#$P_INTERVAL >= 5 && 10#$P_INTERVAL <= 300 )) || die "Il controllo periodico va da 5 a 300 secondi"
  P_INTERVAL=$((10#$P_INTERVAL))
  [[ "$P_CHECK" == - || ( ${#P_CHECK} -le 200 && "$P_CHECK" =~ ^/[A-Za-z0-9._~/-]*$ ) ]] || die "Pagina di controllo non valida: $P_CHECK (es. /salute)"
  for i in "${!P_URLS[@]}"; do
    u="${P_URLS[$i]}"
    [[ "${P_WEIGHTS[$i]}" =~ ^[0-9]{1,3}$ ]] && (( 10#${P_WEIGHTS[$i]} >= 1 && 10#${P_WEIGHTS[$i]} <= 100 )) || die "Peso non valido per $u (da 1 a 100)"
    P_WEIGHTS[$i]=$((10#${P_WEIGHTS[$i]}))
    server_check "$u"
    [[ -z "$U_PATH" || $kind == reverse ]] || die "$u: il percorso è ammesso solo nel tipo «Proxy: reverse»"
    [[ -z "${seen[$U_ORIGIN]:-}" ]] || die "Server ripetuto: $u"
    seen[$U_ORIGIN]=1
  done
  # Impronte di server non più collegati
  for u in "${!P_PINS[@]}"; do
    [[ "${P_PINS[$u]}" =~ ^[0-9a-f]{64}$ ]] || die "Impronta non valida per $u"
    [[ -n "${seen[$u]:-}" && $P_TLS == pin ]] || unset "P_PINS[$u]"
  done
  [[ ${#P_RULES[@]} -le $PROXY_MAX_RULES ]] || die "Troppe regole (massimo $PROXY_MAX_RULES)"
  for i in "${!P_RULES[@]}"; do
    IFS=$'\t' read -r a f t <<<"${P_RULES[$i]}"
    rule_check "$a" "$f" "$t"
  done
}
spec_has_https() { local u; for u in "${P_URLS[@]}"; do [[ "$u" != https://* ]] || return 0; done; return 1; }

# Al server arriva il nome del sito? Con «verify» no: Apache confronta il certificato con il nome
# inviato, che deve quindi essere quello del server
spec_keep_host() { [[ $P_HOST == site ]] && { [[ $P_TLS == pin ]] || ! spec_has_https; }; }

# ---------- Certificati dei server interni ------------------------------------
# server_cert <url> <nome>: certificato presentato dal server, in PEM
server_cert() {
  local h
  url_split "$1" || return 1
  h="$U_HOST"; [[ "$h" != *:* ]] || h="[$h]"
  # Un indirizzo IP non si può inviare come nome (SNI)
  local sni=(-noservername); [[ "$2" =~ ^[0-9.]+$ || "$2" == *:* ]] || sni=(-servername "$2")
  { timeout 10 openssl s_client -connect "$h:$U_PORT" "${sni[@]}" </dev/null 2>/dev/null || true; } | openssl x509 2>/dev/null
}
cert_sha256() { openssl x509 -noout -fingerprint -sha256 | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f'; }
# Nome richiesto al server: quello del sito o quello del server
spec_sni() { if spec_keep_host; then echo "$1"; else url_split "$2"; echo "$U_HOST"; fi; }

# spec_pins <fqdn> <file>: scrive in <file> i certificati accettati. Senza impronta già
# confermata la chiede da terminale. Dal pannello si ferma e stampa su stderr, per ogni
# certificato da confermare: PIN <tab> server <tab> impronta <tab> soggetto <tab> scadenza
spec_pins() {
  local u pem sha ask=0 tmp="$2.new"
  : >"$tmp"
  for u in "${P_URLS[@]}"; do
    [[ "$u" == https://* ]] || continue
    pem="$(server_cert "$u" "$(spec_sni "$1" "$u")")" || die "$u: nessun certificato ricevuto. Il server è acceso e risponde in https?"
    sha="$(cert_sha256 <<<"$pem")"
    # Apache accetta un certificato salvato solo se è autofirmato
    [[ "$(openssl x509 -noout -subject_hash <<<"$pem")" == "$(openssl x509 -noout -issuer_hash <<<"$pem")" ]] \
      || die "$u: il certificato è firmato da un'autorità ($(openssl x509 -noout -issuer <<<"$pem" | sed 's/^issuer=//')). Installa quell'autorità su questo server (update-ca-certificates) e scegli il controllo «certificato riconosciuto»"
    openssl x509 -noout -checkend 0 <<<"$pem" >/dev/null || die "$u: il certificato è scaduto, rinnovalo sul server collegato"
    url_split "$u"
    if [[ "${P_PINS[$U_ORIGIN]:-}" != "$sha" ]]; then
      [[ -z "${P_PINS[$U_ORIGIN]:-}" ]] || warn "$u: il certificato è diverso da quello accettato in precedenza"
      if [[ -t 0 && "${ASSUME_YES:-no}" != yes ]]; then
        info "$u: impronta SHA-256 $sha"
        ask_yes_no "Accettare questo certificato?" n || die "Certificato non accettato"
        P_PINS[$U_ORIGIN]="$sha"
      else
        ask=$((ask + 1))
        printf 'PIN\t%s\t%s\t%s\t%s\n' "$U_ORIGIN" "$sha" "$(openssl x509 -noout -subject <<<"$pem" | sed 's/^subject=//' | tr -d '\t')" \
          "$(date -d "$(openssl x509 -noout -enddate <<<"$pem" | cut -d= -f2)" +%d/%m/%Y)" >&2
      fi
    fi
    printf '%s\n' "$pem" >>"$tmp"
  done
  if [[ $ask -gt 0 ]]; then rm -f "$tmp"; die "Certificati da confermare: $ask"; fi
  chmod 644 "$tmp"; mv -f "$tmp" "$2"
}

# ---------- Configurazione di Apache -----------------------------------------
status_key() {
  if [[ ! -s "$STATUS_KEY_FILE" ]]; then
    install -d -m 755 "$(dirname "$STATUS_KEY_FILE")"
    (umask 077; random_password 40 >"$STATUS_KEY_FILE")
  fi
  cat "$STATUS_KEY_FILE"
}

# Righe comuni a tutti gli inoltri: intestazioni che il visitatore non può falsificare
# e blocco degli anelli (una richiesta che torna allo stesso sito esaurirebbe Apache).
# proxy_common <fqdn> <http|https>
proxy_common() {
  cat <<CONF
    RequestHeader unset X-Forwarded-For
    RequestHeader unset X-Forwarded-Host
    RequestHeader unset X-Forwarded-Server
    RequestHeader set X-Forwarded-Proto "$2"
    RequestHeader set X-Real-IP "expr=%{REMOTE_ADDR}"
    RewriteEngine On
    RewriteCond %{HTTP:X-Server-Setup-Via} "(^|[ ,])${1//./\\.}([ ,]|\$)"
    RewriteRule ^ - [R=508,L]
    RequestHeader append X-Server-Setup-Via "$1"
CONF
  [[ -z "${SITE_PORT:-}" ]] || echo "    RequestHeader set X-Forwarded-Port \"$SITE_PORT\""
}

# proxy_block_port <fqdn> <porta> <http|https>
proxy_block_port() {
  echo "    # Inoltro all'app su 127.0.0.1:$2 (la verifica Let's Encrypt resta locale)"
  echo "    ProxyPreserveHost On"
  proxy_common "$1" "$3"
  cat <<CONF
    ProxyTimeout 300
    ProxyPass /.well-known/acme-challenge/ !
    ProxyPass / http://127.0.0.1:$2/ upgrade=websocket
    ProxyPassReverse / http://127.0.0.1:$2/
CONF
}

rules_block() {
  local r a f t src dst flags
  [[ ${#P_RULES[@]} -gt 0 ]] || return 0
  echo "    # Regole di rewrite: vale la prima che corrisponde. La verifica Let's Encrypt è esclusa"
  echo "    RewriteRule ^/\\.well-known/acme-challenge/ - [L]"
  echo "    RewriteRule ^${PROXY_STATUS_PATH//./\\.}\$ - [L]"
  for r in "${P_RULES[@]}"; do
    IFS=$'\t' read -r a f t <<<"$r"
    src="$(sed 's/[.+]/\\&/g' <<<"${f%\*}")"; dst="${t%\*}"
    if [[ "$f" == *\* ]]; then src="^$src(.*)\$"; else src="^$src\$"; fi
    [[ "$t" != *\* ]] || dst+='$1'
    if [[ $a == rewrite ]]; then flags="PT,L"; else flags="R=$a,L"; fi
    [[ "$dst" != *\?* ]] || flags+=",QSA"
    echo "    RewriteRule \"$src\" \"$dst\" [$flags]"
  done
}

# proxy_block <fqdn> <tipo> <http|https>: usa le variabili P_*
proxy_block() {
  local fqdn="$1" kind="$2" proto="$3" b i opt hc=""
  b="s-$(printf '%s' "$fqdn" | sha256sum | cut -c1-16)"
  echo "    # $(kind_title "$kind")"
  if spec_keep_host; then echo "    ProxyPreserveHost On"; else echo "    ProxyPreserveHost Off"; fi
  proxy_common "$fqdn" "$proto"
  if spec_has_https; then
    echo "    SSLProxyEngine On"
    echo "    SSLProxyVerify require"
    if [[ $P_TLS == pin ]]; then
      echo "    SSLProxyCACertificateFile $(site_ca_file "$fqdn")"
      echo "    SSLProxyCheckPeerName Off"
    else
      echo "    SSLProxyCACertificateFile /etc/ssl/certs/ca-certificates.crt"
      echo "    SSLProxyVerifyDepth 5"
    fi
  fi
  if [[ "$P_CHECK" != - ]]; then
    echo "    ProxyHCExpr risposta_ok {%{REQUEST_STATUS} =~ /^[23]/}"
    hc=" hcmethod=GET hcuri=$P_CHECK hcexpr=risposta_ok hcinterval=$P_INTERVAL hcpasses=1 hcfails=2"
  elif [[ $kind != reverse ]]; then hc=" hcmethod=TCP hcinterval=$P_INTERVAL hcpasses=1 hcfails=2"; fi
  echo "    <Proxy \"balancer://$b\">"
  for i in "${!P_URLS[@]}"; do
    opt="connectiontimeout=3 retry=10 upgrade=websocket route=r$((i + 1))"
    [[ $kind != balancer ]] || opt+=" loadfactor=${P_WEIGHTS[$i]}"
    [[ $kind != failover ]] || opt+=" lbset=$i"
    echo "        BalancerMember \"${P_URLS[$i]}\" $opt$hc"
  done
  if [[ $kind == balancer && $P_STICKY == yes ]]; then echo "        ProxySet lbmethod=byrequests stickysession=srvroute"
  else echo "        ProxySet lbmethod=byrequests"; fi
  echo "    </Proxy>"
  if [[ $kind == balancer && $P_STICKY == yes ]]; then
    echo "    Header add Set-Cookie \"srvroute=.%{BALANCER_WORKER_ROUTE}e; path=/; HttpOnly; SameSite=Lax$([[ $proto != https ]] || echo "; Secure")\" env=BALANCER_ROUTE_CHANGED"
  fi
  rules_block
  cat <<CONF
    # Stato dei server, solo per site-ctl.sh (da questo server e con la chiave)
    ProxyStatus On
    <Location "$PROXY_STATUS_PATH">
        SetHandler server-status
        <RequireAll>
            Require local
            Require expr "%{HTTP:X-Status-Key} == '$(status_key)'"
        </RequireAll>
    </Location>
    ProxyTimeout 300
    ProxyPass $PROXY_STATUS_PATH !
    ProxyPass /.well-known/acme-challenge/ !
    ProxyPass / "balancer://$b/"
    ProxyPassReverse / "balancer://$b/"
CONF
  # Server con un percorso: corregge anche i reindirizzamenti scritti con il nome del sito o senza nome
  [[ $kind != reverse ]] || { url_split "${P_URLS[0]}"; [[ -z "$U_PATH" ]] || printf '    ProxyPassReverse / "%s/"\n' "http://$fqdn${SITE_PORT:+:$SITE_PORT}$U_PATH" "https://$fqdn${SITE_PORT:+:$SITE_PORT}$U_PATH" "$U_PATH"; }
}

# Moduli Apache necessari a un tipo di sito
kind_modules() {
  case "$1" in
    port) echo "proxy proxy_http headers rewrite" ;;
    reverse|balancer|failover)
      echo "proxy proxy_http headers rewrite ssl slotmem_shm proxy_balancer lbmethod_byrequests proxy_hcheck status" ;;
  esac
}

# ---------- Stato e prova dei server -----------------------------------------
# proxy_states <fqdn>: per ogni server, nell'ordine: ok|down|unknown
proxy_states() {
  local scheme=http port=80 out i n s
  case "$(site_meta_get "$1" SSL)" in yes|self) scheme=https; port=443 ;; esac
  s="$(site_meta_get "$1" PORT)"; port="${s:-$port}"
  out="$(curl -sk --noproxy "$1" -m 4 --resolve "$1:$port:127.0.0.1" -H @<(printf 'X-Status-Key: %s' "$(status_key)") "$scheme://$1:$port$PROXY_STATUS_PATH?auto" 2>/dev/null || true)"
  n="$(grep -c '^server' "$(site_spec_file "$1")" || true)"
  for ((i = 0; i < n; i++)); do
    s="$(sed -n "s/^ProxyBalancer\[0\]Worker\[$i\]Status: //p" <<<"$out")"
    if [[ -z "$s" ]]; then echo unknown
    elif [[ "$s" =~ (Err|HcFl|Dis|Stop) ]]; then echo down
    else echo ok; fi
  done
}

# proxy_probe <fqdn> <url>: una richiesta al server come la farebbe il sito.
# Stampa: ok|fail <tab> spiegazione
proxy_probe() {
  local name path code t rc=0 out args=(-s -o /dev/null -m 8 --connect-timeout 4 --noproxy '*' -w '%{http_code} %{time_total}')
  url_split "$2" || { printf 'fail\tindirizzo non valido\n'; return; }
  path="$U_PATH/"; [[ "$P_CHECK" == - ]] || path="$P_CHECK"
  local h="$U_HOST"; [[ "$h" != *:* ]] || h="[$h]"
  name="$h"
  if spec_keep_host; then name="$1"; fi
  args+=(--connect-to "$name:$U_PORT:$h:$U_PORT")
  if [[ $U_SCHEME == https && $P_TLS == pin ]]; then
    local sha; sha="$(server_cert "$2" "$(spec_sni "$1" "$2")" | cert_sha256 2>/dev/null || true)"
    if [[ -n "$sha" && "$sha" != "${P_PINS[$U_ORIGIN]:-}" ]]; then
      printf 'fail\til certificato è cambiato: salva di nuovo il sito per accettare quello nuovo\n'; return
    fi
    args+=(-k)
  fi
  out="$(curl "${args[@]}" "$U_SCHEME://$name:$U_PORT$path" 2>/dev/null)" || rc=$?
  read -r code t <<<"$out" || true
  case $rc in
    0)  if [[ "$P_CHECK" != - && ! "$code" =~ ^[23] ]]; then printf 'fail\tla pagina di controllo risponde %s\n' "$code"
        elif [[ "$code" == 5* ]]; then printf 'fail\trisponde con errore %s\n' "$code"
        else printf 'ok\trisponde %s in %s s\n' "$code" "${t/./,}"; fi ;;
    6)  printf 'fail\tnome non trovato nel DNS\n' ;;
    7)  printf 'fail\tcollegamento rifiutato o server irraggiungibile\n' ;;
    28) printf 'fail\tnessuna risposta in tempo\n' ;;
    60|51) printf 'fail\tcertificato non riconosciuto o con un altro nome\n' ;;
    *)  printf 'fail\terrore di comunicazione (%s)\n' "$rc" ;;
  esac
}

# ---------- Siti creati prima della 0.16.0 -----------------------------------
# Aggiunge le righe di proxy_common agli inoltri già esistenti, senza toccare altro
proxy_headers_fix() {
  local m fq v changed=()
  for m in "$SITES_META_DIR"/*.conf; do
    [[ -f "$m" ]] || continue
    fq="$(basename "$m" .conf)"; v="/etc/apache2/sites-available/$fq.conf"
    [[ "$(site_kind "$fq")" == port && -f "$v" ]] && ! grep -q 'X-Server-Setup-Via' "$v" || continue
    apache_guard "$v"; changed+=("$fq")
    H="$(proxy_common "$fq" http)" S="$(proxy_common "$fq" https)" awk '
      /<VirtualHost/ { s = /:443>/ }
      /RequestHeader set X-Forwarded-Proto/ { next }
      { print }
      /^ *ProxyPreserveHost On/ { print (s ? ENVIRON["S"] : ENVIRON["H"]) }' "$v" >"$v.tmp"
    cat "$v.tmp" >"$v"; rm -f "$v.tmp"
  done
  [[ ${#changed[@]} -gt 0 ]] || return 0
  a2enmod -q headers rewrite >/dev/null
  reload_apache
  ok "Inoltri aggiornati: ${changed[*]}"
}
