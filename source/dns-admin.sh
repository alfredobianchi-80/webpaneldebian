#!/usr/bin/env bash
# =============================================================================
# dns-admin.sh - Gestione di zone e record del server DNS (PowerDNS)
# =============================================================================
# Uso: sudo ./dns-admin.sh <comando> [argomenti]
#
# Zone
#   zone-list   [--tsv]                  zone con numero di record, DNSSEC e seriale
#   zone-add    <dominio> [--ip IP] [--empty]
#                                        crea la zona con SOA e NS; senza --empty
#                                        aggiunge anche i record per siti e posta
#   zone-del    <dominio>                elimina la zona e tutti i suoi record
#   zone-sync   <dominio> [--quiet]      aggiunge i record mancanti per siti, posta,
#                                        FTP e nameserver (non tocca quelli esistenti)
#   zone-sync-all [--quiet]              come zone-sync, per tutte le zone
#   zone-check  <dominio>                controlla la zona
#   zone-export <dominio>                mostra la zona in formato BIND
#   zone-keys   <dominio> <cartella>     salva nella cartella le chiavi DNSSEC, con i comandi
#                                        per ricaricarle (contiene le chiavi private)
#
# Record ("nome" relativo alla zona: @ per il dominio stesso, www, _dmarc, *)
#   record-list <dominio> [--tsv]        id, nome, tipo, TTL, contenuto
#   record-add  <dominio> <nome> <tipo> <contenuto> [ttl]
#   record-edit <dominio> <id> <contenuto> [ttl]
#   record-del  <dominio> <id>
#
#   Tipi: A AAAA CNAME MX TXT SRV CAA NS. Esempi di contenuto:
#     A 203.0.113.10 | CNAME www.esempio.it | MX "10 mail.esempio.it"
#     TXT "v=spf1 mx -all" | SRV "10 5 5060 sip.esempio.it" | CAA "0 issue letsencrypt.org"
#
# DNSSEC
#   dnssec-on   <dominio>                firma la zona e mostra i record DS
#   dnssec-off  <dominio>
#   ds          <dominio>                record DS da comunicare al registrar
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
# shellcheck source=lib/mail.sh
source "$BASE/lib/mail.sh"
require_root
load_config

usage() { sed -n '3,38p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
need() { [[ -n "${1:-}" ]] || usage 1; }
[[ -f /etc/powerdns/pdns.d/gmysql.conf ]] || die "Server DNS non installato: esegui 06-dns-server.sh"

DB="${DNS_DB_NAME:-powerdns}"
TTL="${DNS_TTL:-3600}"
read -r -a NS_LIST <<<"${DNS_NS:-}"
HOSTMASTER="${DNS_HOSTMASTER:-hostmaster.${NS_LIST[0]#*.}}"; HOSTMASTER="${HOSTMASTER/@/.}"
TYPES=" A AAAA CNAME MX TXT SRV CAA NS "

# Opzioni globali
TSV=no; QUIET=no; EMPTY=no; IP4="${DNS_DEFAULT_IP:-}"; args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tsv)   TSV=yes ;;
    --quiet) QUIET=yes ;;
    --empty) EMPTY=yes ;;
    --ip)    IP4="${2:-}"; shift ;;
    *)       args+=("$1") ;;
  esac
  shift
done
set -- "${args[@]}"
cmd="${1:-help}"; shift || true
[[ -n "$IP4" ]] || IP4="$(primary_ip)"
IP6="${DNS_DEFAULT_IPV6:-}"

sql() { mariadb -N -B "$DB" -e "$1"; }
q() { local s="${1//\\/\\\\}"; s="${s//\'/\\\'}"; printf "'%s'" "$s"; }   # stringa SQL
say() { [[ $QUIET == yes ]] || ok "$*"; }
row() { if [[ $TSV == yes ]]; then local IFS=$'\t'; echo "$*"; else printf "$FMT" "$@"; fi; }

valid_zone() { valid_domain "$1" || die "Dominio non valido: $1"; }
zone_id() { sql "SELECT id FROM domains WHERE name=$(q "$1")"; }
need_zone() { ZID="$(zone_id "$1")"; [[ -n "$ZID" ]] || die "La zona $1 non esiste"; }
is_ipv4() {
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local o; for o in "${BASH_REMATCH[@]:1}"; do [[ $o -le 255 ]] || return 1; done
}
is_ipv6() { [[ "$1" =~ ^[0-9a-fA-F:.]+$ && "$1" == *:*:* && ${#1} -le 45 ]]; }
valid_ttl() { [[ "$1" =~ ^[0-9]{2,7}$ && $1 -ge 60 && $1 -le 604800 ]] || die "TTL non valido (60-604800): $1"; }

# Nome assoluto (senza punto finale) da un nome relativo o completo
abs_name() {  # abs_name <zona> <nome>
  local z="$1" n="${2,,}"
  n="${n%.}"
  if [[ "$n" == "@" || "$n" == "$z" ]]; then echo "$z"; return; fi
  [[ "$n" == *".$z" ]] && n="${n%."$z"}"
  [[ "$n" =~ ^(\*|(\*\.)?[a-z0-9_]([a-z0-9_-]{0,62})(\.[a-z0-9_]([a-z0-9_-]{0,62}))*)$ ]] \
    || die "Nome non valido: $2"
  echo "$n.$z"
}
rel_name() { [[ "$2" == "$1" ]] && echo "@" || echo "${2%."$1"}"; }

# Destinazione di CNAME/NS/MX/SRV: un nome senza punti è relativo alla zona
target() {  # target <zona> <nome>
  local t="${2,,}"; t="${t%.}"
  valid_domain "$t" || [[ "$t" =~ ^[a-z0-9_-]+$ ]] || die "Destinazione non valida: $2"
  [[ "$t" == *.* ]] || t="$t.$1"
  echo "$t"
}

# Testo di un record TXT: tra virgolette, diviso in parti da 255 caratteri
txt_content() {
  local v="$1" out="" part
  if [[ "$v" == \"*\" ]]; then echo "$v"; return; fi
  v="${v//\\/\\\\}"; v="${v//\"/\\\"}"
  while [[ -n "$v" ]]; do part="${v:0:255}"; v="${v:255}"; out+="${out:+ }\"$part\""; done
  echo "$out"
}

# Controlla e normalizza il contenuto per il tipo indicato
content_for() {  # content_for <zona> <tipo> <contenuto>
  local z="$1" t="$2" c="$3" tg
  [[ -n "$c" && ${#c} -le 4000 ]] || die "Contenuto vuoto o troppo lungo"
  [[ "$c" != *[[:cntrl:]]* ]] || die "Il contenuto contiene caratteri non ammessi"
  case "$t" in
    A)     is_ipv4 "$c" || die "Indirizzo IPv4 non valido: $c"; echo "$c" ;;
    AAAA)  is_ipv6 "$c" || die "Indirizzo IPv6 non valido: $c"; echo "${c,,}" ;;
    CNAME|NS) target "$z" "$c" ;;
    MX)    local p=10
           if [[ "$c" =~ ^([0-9]{1,5})[[:space:]]+([^[:space:]]+)$ ]]; then p="${BASH_REMATCH[1]}"; c="${BASH_REMATCH[2]}"; fi
           tg="$(target "$z" "$c")" || exit 1
           echo "$p $tg" ;;
    SRV)   [[ "$c" =~ ^([0-9]{1,5})[[:space:]]+([0-9]{1,5})[[:space:]]+([0-9]{1,5})[[:space:]]+([^[:space:]]+)$ ]] \
             || die "SRV: scrivi priorità peso porta destinazione (es. 10 5 5060 sip.esempio.it)"
           local s="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"; tg="${BASH_REMATCH[4]}"
           [[ "$tg" == "." ]] || { tg="$(target "$z" "$tg")" || exit 1; }
           echo "$s $tg" ;;
    CAA)   [[ "$c" =~ ^([0-9]{1,3})[[:space:]]+(issue|issuewild|iodef)[[:space:]]+\"?([^\"]*)\"?$ ]] \
             || die "CAA: scrivi flag tag valore (es. 0 issue letsencrypt.org)"
           echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} \"${BASH_REMATCH[3]}\"" ;;
    TXT)   txt_content "$c" ;;
    *)     die "Tipo non ammesso: $t (ammessi:$TYPES)" ;;
  esac
}

# Dopo una modifica: seriale +1, dati DNSSEC aggiornati, cache svuotata
zone_changed() {
  pdnsutil rectify-zone "$1" >/dev/null 2>&1 || true
  pdnsutil increase-serial "$1" >/dev/null
  pdns_control purge "$1\$" >/dev/null 2>&1 || true
}

# Controlla la zona; in caso di errore esegue il comando di ripristino
check_or_rollback() {  # check_or_rollback <zona> <sql di ripristino>
  local out
  pdnsutil rectify-zone "$1" >/dev/null 2>&1 || true
  if ! out="$(pdnsutil check-zone "$1" 2>&1)"; then
    sql "$2"
    pdnsutil rectify-zone "$1" >/dev/null 2>&1 || true
    echo "$out" | grep -viE '^(checked|\[info\])' | head -n 5 >&2
    die "La zona $1 non sarebbe valida: modifica annullata"
  fi
}

# Per MX e SRV PowerDNS tiene la priorità in una colonna a parte
split_prio() {  # split_prio <tipo> <contenuto>  ->  PRIO e BODY
  PRIO=0; BODY="$2"
  if [[ $1 == MX || $1 == SRV ]]; then PRIO="${2%% *}"; BODY="${2#* }"; fi
}
insert_record() {  # insert_record <zona> <nome assoluto> <tipo> <contenuto> [ttl]
  split_prio "$3" "$4"
  sql "INSERT INTO records (domain_id, name, type, content, ttl, prio, disabled, auth)
       VALUES ($ZID, $(q "$2"), '$3', $(q "$BODY"), ${5:-$TTL}, $PRIO, 0, 1); SELECT LAST_INSERT_ID();"
}
# Contenuto completo (con la priorità per MX e SRV)
FULL="IF(type IN ('MX','SRV'), CONCAT(prio, ' ', content), content)"

# Aggiunge un record solo se non esiste già un record dello stesso nome e tipo
# (né un CNAME con quel nome). Con un quarto argomento il controllo vale solo
# per i TXT che iniziano con quel prefisso (es. "v=spf1").
ADDED=0
ensure() {  # ensure <nome assoluto> <tipo> <contenuto> [prefisso TXT]
  local n="$1" t="$2" c="$3" cond="type='$2'"
  [[ -n "${4:-}" ]] && cond="type='TXT' AND content LIKE $(q "\"$4%")"
  if [[ -n "$(sql "SELECT id FROM records WHERE domain_id=$ZID AND name=$(q "$n") AND ($cond OR type='CNAME') LIMIT 1")" ]]; then
    return 0
  fi
  [[ $t == CNAME && -n "$(sql "SELECT id FROM records WHERE domain_id=$ZID AND name=$(q "$n") AND type IS NOT NULL LIMIT 1")" ]] && return 0
  insert_record "$ZONE" "$n" "$t" "$c" >/dev/null
  ADDED=$((ADDED + 1))
  [[ $QUIET == yes ]] || info "Aggiunto $(rel_name "$ZONE" "$n") $t $c"
}
in_zone() { [[ "$1" == "$ZONE" || "$1" == *".$ZONE" ]]; }
ensure_addr() {
  ensure "$1" A "$IP4"
  [[ -n "$IP6" ]] && ensure "$1" AAAA "$IP6"
  return 0
}

# Record per siti, posta, FTP e nameserver della zona $ZONE
sync_zone() {
  local f n v
  # Nameserver dentro la zona (record glue): il primo è questo server
  if in_zone "${NS_LIST[0]}"; then ensure_addr "${NS_LIST[0]}"; fi
  for n in "${NS_LIST[@]:1}"; do
    if in_zone "$n" && [[ -z "$(sql "SELECT id FROM records WHERE domain_id=$ZID AND name=$(q "$n") AND type IN ('A','AAAA') LIMIT 1")" ]]; then
      warn "Aggiungi a mano il record A di $n (IP del DNS secondario)"
    fi
  done
  # Siti web: nome principale e alias che appartengono alla zona
  for f in "$SITES_META_DIR"/*.conf; do
    [[ -f "$f" ]] || continue
    # shellcheck disable=SC2013  # i nomi sono separati da spazi
    for n in $(sed -n 's/^\(FQDN\|ALIASES\)="\(.*\)"$/\2/p' "$f"); do
      in_zone "$n" && ensure_addr "$n"
    done
  done
  # Server di posta, FTP e nome del server
  for n in "${MAIL_HOSTNAME:-}" "${FTP_HOSTNAME:-}" "${SERVER_HOSTNAME:-}"; do
    [[ -n "$n" ]] && in_zone "$n" && ensure_addr "$n"
  done
  # Dominio di posta: MX, SPF, DMARC e DKIM
  if [[ -n "$(mariadb -N -e "SELECT name FROM \`${MAIL_DB_NAME:-mailserver}\`.virtual_domains WHERE name=$(q "$ZONE")" 2>/dev/null)" ]]; then
    ensure "$ZONE" MX "10 ${MAIL_HOSTNAME:-mail.$ZONE}"
    ensure "$ZONE" TXT "$(txt_content "v=spf1 mx -all")" "v=spf1"
    v="v=DMARC1; p=${DMARC_POLICY:-none}; adkim=r; aspf=r"
    [[ -n "${DMARC_RUA:-}" ]] && v="$v; rua=mailto:$DMARC_RUA"
    ensure "_dmarc.$ZONE" TXT "$(txt_content "$v")"
    if v="$(dkim_txt_value "$ZONE" 2>/dev/null)"; then
      ensure "$DKIM_SELECTOR._domainkey.$ZONE" TXT "$(txt_content "$v")"
    fi
  fi
}

ZONE=""; ZID=""
case "$cmd" in
  zone-list)
    FMT='%-36s %8s %8s %-8s %s\n'
    [[ $TSV == yes ]] || row ZONA RECORD DNSSEC TIPO SERIALE
    sql "SELECT d.name, (SELECT COUNT(*) FROM records r WHERE r.domain_id=d.id AND r.type IS NOT NULL),
           IF((SELECT COUNT(*) FROM cryptokeys k WHERE k.domain_id=d.id AND k.active=1)>0,'yes','no'), d.type,
           (SELECT SUBSTRING_INDEX(SUBSTRING_INDEX(content,' ',3),' ',-1) FROM records s WHERE s.domain_id=d.id AND s.type='SOA' LIMIT 1)
         FROM domains d ORDER BY d.name" \
      | while IFS=$'\t' read -r z n s t se; do row "$z" "$n" "$s" "$t" "$se"; done ;;

  zone-add)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"
    [[ ${#NS_LIST[@]} -ge 1 ]] || die "DNS_NS non impostato in config/server.conf"
    is_ipv4 "$IP4" || die "Indirizzo IPv4 non valido: $IP4 (usa --ip)"
    [[ -z "$(zone_id "$ZONE")" ]] || die "La zona $ZONE esiste già"
    kind=NATIVE; [[ -n "${DNS_SECONDARY_IPS:-}" ]] && kind=MASTER
    ZID="$(sql "INSERT INTO domains (name, type) VALUES ($(q "$ZONE"), '$kind'); SELECT LAST_INSERT_ID();")"
    insert_record "$ZONE" "$ZONE" SOA "${NS_LIST[0]} $HOSTMASTER $(date +%Y%m%d)01 10800 3600 604800 3600" >/dev/null
    for n in "${NS_LIST[@]}"; do insert_record "$ZONE" "$ZONE" NS "$n" >/dev/null; done
    if [[ $EMPTY == no ]]; then
      ensure_addr "$ZONE"
      sync_zone
    fi
    zone_changed "$ZONE"
    ok "Zona $ZONE creata ($((${#NS_LIST[@]} + 1 + ADDED)) record)"
    [[ $QUIET == yes ]] || info "Presso il registrar imposta i nameserver: ${NS_LIST[*]}" ;;

  zone-del)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    ask_yes_no "Eliminare la zona $ZONE con tutti i record?" n || exit 0
    pdnsutil delete-zone "$ZONE" >/dev/null
    pdns_control purge "$ZONE\$" >/dev/null 2>&1 || true
    ok "Zona $ZONE eliminata" ;;

  zone-sync)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"
    ZID="$(zone_id "$ZONE")"
    if [[ -z "$ZID" ]]; then [[ $QUIET == yes ]] && exit 0; die "La zona $ZONE non esiste"; fi
    is_ipv4 "$IP4" || die "Indirizzo IPv4 non valido: $IP4"
    sync_zone
    if [[ $ADDED -gt 0 ]]; then zone_changed "$ZONE"; ok "Zona $ZONE: $ADDED record aggiunti"
    else say "Zona $ZONE: nessun record da aggiungere"; fi ;;

  zone-sync-all)
    for ZONE in $(sql "SELECT name FROM domains ORDER BY name"); do
      ZID="$(zone_id "$ZONE")"; ADDED=0
      sync_zone
      if [[ $ADDED -gt 0 ]]; then zone_changed "$ZONE"; ok "Zona $ZONE: $ADDED record aggiunti"; fi
    done ;;

  zone-check)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    pdnsutil check-zone "$ZONE" 2>&1 ;;

  zone-export)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    # La riga "$ORIGIN ." va conservata: i nomi non finiscono con un punto e senza quella riga,
    # ricaricando il file, diventerebbero esempio.it.esempio.it
    # shellcheck disable=SC2016
    out="$(pdnsutil list-zone "$ZONE" 2>/dev/null)"
    # shellcheck disable=SC2016
    grep -q '^\$ORIGIN' <<<"$out" || echo '$ORIGIN .'
    echo "$out" ;;

  zone-keys)
    ZONE="${1,,}"; need "$ZONE"; need "${2:-}"; valid_zone "$ZONE"; need_zone "$ZONE"
    [[ ! -e "$2" ]] || die "$2 esiste già"
    (umask 077; mkdir -- "$2")
    {
      echo "Chiavi DNSSEC della zona $ZONE. Dopo aver caricato la zona su un altro server:"; echo
    } >"$2/LEGGIMI.txt"
    n=0
    while read -r id flags active published; do
      [[ -n "$id" ]] || continue
      # 257 = KSK, 256 = ZSK. pdnsutil crea una sola chiave con le due funzioni (CSK): flag 257
      t=ksk; [[ $flags == 256 ]] && t=zsk
      (umask 077; pdnsutil export-zone-key "$ZONE" "$id" >"$2/chiave-$id-$t.private") || die "Esportazione della chiave $id non riuscita"
      grep -q PrivateKey "$2/chiave-$id-$t.private" || die "Esportazione della chiave $id non riuscita"
      echo "pdnsutil import-zone-key $ZONE chiave-$id-$t.private $([[ $active == 1 ]] && echo active || echo inactive) $t $([[ $published == 1 ]] && echo published || echo unpublished)" >>"$2/LEGGIMI.txt"
      n=$((n + 1))
    done < <(sql "SELECT id, flags, active, published FROM cryptokeys WHERE domain_id=$ZID ORDER BY id")
    p="$(sql "SELECT content FROM domainmetadata WHERE domain_id=$ZID AND kind='NSEC3PARAM' LIMIT 1")"
    [[ -z "$p" ]] || echo "pdnsutil set-nsec3 $ZONE '$p'" >>"$2/LEGGIMI.txt"
    echo "pdnsutil rectify-zone $ZONE" >>"$2/LEGGIMI.txt"
    ok "Chiavi salvate: $n" ;;

  record-list)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    FMT='%6s  %-28s %-6s %6s  %s\n'
    [[ $TSV == yes ]] || row ID NOME TIPO TTL CONTENUTO
    sql "SELECT id, name, type, ttl, $FULL FROM records WHERE domain_id=$ZID AND type IS NOT NULL
         ORDER BY type<>'SOA', type<>'NS', name<>$(q "$ZONE"), name, type, content" \
      | while IFS=$'\t' read -r id n t ttl c; do row "$id" "$(rel_name "$ZONE" "$n")" "$t" "$ttl" "$c"; done ;;

  record-add)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    need "${2:-}"; need "${3:-}"; need "${4:-}"
    t="${3^^}"; [[ "$TYPES" == *" $t "* ]] || die "Tipo non ammesso: $3 (ammessi:$TYPES)"
    n="$(abs_name "$ZONE" "$2")" || exit 1; c="$(content_for "$ZONE" "$t" "$4")" || exit 1
    ttl="${5:-$TTL}"; valid_ttl "$ttl"
    [[ $t == NS && $n == "$ZONE" ]] && die "I nameserver del dominio si impostano con DNS_NS"
    [[ -z "$(sql "SELECT id FROM records WHERE domain_id=$ZID AND name=$(q "$n") AND type='$t' AND $FULL=$(q "$c")")" ]] \
      || die "Il record esiste già"
    id="$(insert_record "$ZONE" "$n" "$t" "$c" "$ttl")"
    check_or_rollback "$ZONE" "DELETE FROM records WHERE id=$id"
    zone_changed "$ZONE"
    ok "Record aggiunto: $(rel_name "$ZONE" "$n") $t $c" ;;

  record-edit)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    id="${2:-}"; [[ "$id" =~ ^[0-9]+$ ]] || die "Id non valido: $id"; need "${3:-}"
    IFS=$'\t' read -r n t oc ottl op <<<"$(sql "SELECT name, type, content, ttl, prio FROM records WHERE id=$id AND domain_id=$ZID")"
    [[ -n "${t:-}" ]] || die "Record $id non trovato nella zona $ZONE"
    [[ $t != SOA ]] || die "Il record SOA è gestito in automatico"
    [[ $t == NS && $n == "$ZONE" ]] && die "I nameserver del dominio si impostano con DNS_NS"
    c="$(content_for "$ZONE" "$t" "$3")" || exit 1; ttl="${4:-$ottl}"; valid_ttl "$ttl"
    split_prio "$t" "$c"
    sql "UPDATE records SET content=$(q "$BODY"), prio=$PRIO, ttl=$ttl WHERE id=$id"
    check_or_rollback "$ZONE" "UPDATE records SET content=$(q "$oc"), prio=$op, ttl=$ottl WHERE id=$id"
    zone_changed "$ZONE"
    ok "Record aggiornato: $(rel_name "$ZONE" "$n") $t $c" ;;

  record-del)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    id="${2:-}"; [[ "$id" =~ ^[0-9]+$ ]] || die "Id non valido: $id"
    IFS=$'\t' read -r n t c <<<"$(sql "SELECT name, type, $FULL FROM records WHERE id=$id AND domain_id=$ZID")"
    [[ -n "${t:-}" ]] || die "Record $id non trovato nella zona $ZONE"
    [[ $t != SOA ]] || die "Il record SOA non si può eliminare"
    [[ $t == NS && $n == "$ZONE" ]] && die "I nameserver del dominio si impostano con DNS_NS"
    sql "DELETE FROM records WHERE id=$id"
    zone_changed "$ZONE"
    ok "Record eliminato: $(rel_name "$ZONE" "$n") $t $c" ;;

  dnssec-on)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    if [[ -n "$(sql "SELECT id FROM cryptokeys WHERE domain_id=$ZID AND active=1 LIMIT 1")" ]]; then
      info "La zona $ZONE è già firmata"
    else
      pdnsutil secure-zone "$ZONE" >/dev/null 2>&1 || die "Firma della zona non riuscita"
      zone_changed "$ZONE"
      ok "DNSSEC attivo per $ZONE"
    fi
    echo "Record DS da comunicare al registrar:"
    pdnsutil export-zone-ds "$ZONE" 2>/dev/null | grep -E 'IN[[:space:]]+DS[[:space:]]+[0-9]+ [0-9]+ 2 ' ;;

  dnssec-off)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    ask_yes_no "Disattivare DNSSEC per $ZONE? Togli prima il record DS presso il registrar." n || exit 0
    pdnsutil disable-dnssec "$ZONE" >/dev/null 2>&1 || die "Disattivazione non riuscita"
    zone_changed "$ZONE"
    ok "DNSSEC disattivato per $ZONE" ;;

  ds)
    ZONE="${1,,}"; need "$ZONE"; valid_zone "$ZONE"; need_zone "$ZONE"
    [[ -n "$(sql "SELECT id FROM cryptokeys WHERE domain_id=$ZID AND active=1 LIMIT 1")" ]] || die "La zona $ZONE non è firmata"
    pdnsutil export-zone-ds "$ZONE" 2>/dev/null | grep -E 'IN[[:space:]]+DS[[:space:]]+[0-9]+ [0-9]+ 2 ' ;;

  help|-h|--help) usage 0 ;;
  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
