#!/usr/bin/env bash
# =============================================================================
# mail-admin.sh - Gestione domini, caselle e alias del server di posta
# =============================================================================
# Uso: sudo ./mail-admin.sh <comando> [argomenti]
#
#   domain-add   <dominio>                aggiunge un dominio
#   domain-del   <dominio>                elimina dominio, caselle e alias (non i file)
#   domain-list
#   user-add     <email> [quota_mb]       crea casella (password chiesta o generata)
#   user-passwd  <email>                  cambia password
#   user-del     <email>                  elimina casella (i messaggi restano su disco)
#   user-enable  <email> | user-disable <email>
#   user-quota   <email> <mb>             imposta la quota (0 = illimitata)
#   quota        [dominio|email]          spazio usato e quota delle caselle
#   user-list    [dominio]
#   alias-add    <da@dominio> <a@altro>   inoltro; "@dominio" come origine = catch-all
#   alias-del    <da@dominio> <a@altro>
#   alias-list   [dominio]
#   dns          <dominio>                record DNS da creare (MX, SPF, DKIM, DMARC)
#   dkim-check   <dominio>                verifica che il record DKIM pubblicato sia giusto
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
require_root
load_config
# shellcheck source=lib/mail.sh
source "$BASE/lib/mail.sh"
DB="${MAIL_DB_NAME:-mailserver}"
VMAIL_DIR="${VMAIL_DIR:-/var/vmail}"

usage() { sed -n '3,24p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
sql()   { mariadb -N -B "$DB" -e "$1"; }

valid_domain() { [[ "$1" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$ ]]; }
valid_email()  { [[ "$1" =~ ^[a-z0-9._%+-]+@([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$ ]]; }
need() { [[ -n "${1:-}" ]] || usage 1; }

domain_id() {
  local id; id="$(sql "SELECT id FROM virtual_domains WHERE name='$1'")"
  [[ -n "$id" ]] || die "Dominio $1 non presente: aggiungilo con domain-add"
  echo "$id"
}

read_password() {
  local p1 p2
  if [[ ! -t 0 ]]; then read -r p1; echo "$p1"; return; fi
  read -r -s -p "Password (vuota = generata): " p1; echo >&2
  if [[ -z "$p1" ]]; then
    p1="$(random_password 16)"; echo "Password generata: $p1" >&2
  else
    read -r -s -p "Ripeti password: " p2; echo >&2
    [[ "$p1" == "$p2" ]] || die "Le password non coincidono"
    [[ ${#p1} -ge 10 ]] || die "Password troppo corta (minimo 10 caratteri)"
  fi
  echo "$p1"
}

hash_password() { doveadm pw -s SHA512-CRYPT -p "$1"; }

cmd="${1:-help}"; shift || true
a1="${1:-}"; a1="${a1,,}"
a2="${2:-}"; a2="${a2,,}"
# Gli argomenti finiscono in query SQL: ammessi solo caratteri da indirizzo email
for a in "$a1" "$a2"; do
  [[ -z "$a" || "$a" =~ ^[a-z0-9._%+@-]+$ ]] || die "Carattere non ammesso in: $a"
done

case "$cmd" in
  domain-add)
    need "$a1"; valid_domain "$a1" || die "Dominio non valido: $a1"
    sql "INSERT INTO virtual_domains (name) VALUES ('$a1')"
    ok "Dominio $a1 aggiunto"
    if dkim_enabled; then dkim_add_domain "$a1"; dkim_reload; ok "Chiave DKIM creata"; fi
    # Record DNS, se la zona del dominio è gestita dal server DNS di questo server
    if is_yes "${DNS_AUTO_RECORDS:-yes}" && [[ -f /etc/powerdns/pdns.d/gmysql.conf && -f "$BASE/dns-admin.sh" ]]; then
      bash "$BASE/dns-admin.sh" zone-sync "$a1" --quiet || warn "Record DNS non aggiornati: usa dns-admin.sh zone-sync $a1"
    fi
    print_mail_dns "$a1" "$(primary_ip)" ;;
  domain-del)
    need "$a1"; domain_id "$a1" >/dev/null
    ask_yes_no "Eliminare $a1 con tutte le caselle e gli alias?" n || exit 0
    sql "DELETE FROM virtual_domains WHERE name='$a1'"
    if dkim_enabled; then dkim_del_domain "$a1"; dkim_reload; fi
    ok "Dominio $a1 eliminato. I messaggi restano in $VMAIL_DIR/$a1" ;;
  domain-list)
    mariadb -t "$DB" -e "SELECT d.name AS dominio, d.active AS attivo,
      (SELECT COUNT(*) FROM virtual_users u WHERE u.domain_id=d.id) AS caselle,
      (SELECT COUNT(*) FROM virtual_aliases a WHERE a.domain_id=d.id) AS alias
      FROM virtual_domains d ORDER BY d.name" ;;

  user-add)
    need "$a1"; valid_email "$a1" || die "Email non valida: $a1"
    quota="${2:-0}"; [[ "$quota" =~ ^[0-9]+$ ]] || die "Quota non valida: $quota"
    did="$(domain_id "${a1#*@}")"
    [[ -z "$(sql "SELECT id FROM virtual_users WHERE email='$a1'")" ]] || die "$a1 esiste già"
    pw="$(read_password)"; h="$(hash_password "$pw")"
    sql "INSERT INTO virtual_users (domain_id,email,password,quota_mb) VALUES ($did,'$a1','$h',$quota)"
    ok "Casella $a1 creata" ;;
  user-passwd)
    need "$a1"; [[ -n "$(sql "SELECT id FROM virtual_users WHERE email='$a1'")" ]] || die "$a1 non esiste"
    pw="$(read_password)"; h="$(hash_password "$pw")"
    sql "UPDATE virtual_users SET password='$h' WHERE email='$a1'"
    ok "Password di $a1 aggiornata" ;;
  user-del)
    need "$a1"; [[ -n "$(sql "SELECT id FROM virtual_users WHERE email='$a1'")" ]] || die "$a1 non esiste"
    ask_yes_no "Eliminare la casella $a1?" n || exit 0
    sql "DELETE FROM virtual_users WHERE email='$a1'"
    ok "Casella $a1 eliminata. I messaggi restano in $VMAIL_DIR/${a1#*@}/${a1%@*}" ;;
  user-enable|user-disable)
    need "$a1"; v=$([[ $cmd == user-enable ]] && echo 1 || echo 0)
    sql "UPDATE virtual_users SET active=$v WHERE email='$a1'"; ok "$a1: attivo=$v" ;;
  user-quota)
    need "$a1"; need "$a2"; [[ "$a2" =~ ^[0-9]+$ ]] || die "Quota non valida: $a2"
    [[ -n "$(sql "SELECT id FROM virtual_users WHERE email='$a1'")" ]] || die "$a1 non esiste"
    sql "UPDATE virtual_users SET quota_mb=$a2 WHERE email='$a1'"; ok "$a1: quota $a2 MB" ;;
  quota)
    # Usa la quota reale di Dovecot (spazio in KB)
    if [[ "$a1" == *@* ]]; then users="$a1"
    elif [[ -n "$a1" ]]; then users="$(sql "SELECT u.email FROM virtual_users u JOIN virtual_domains d ON d.id=u.domain_id WHERE d.name='$a1' ORDER BY u.email")"
    else users="$(sql "SELECT email FROM virtual_users ORDER BY email")"; fi
    printf '%-40s %12s %12s %6s\n' "CASELLA" "USATO" "QUOTA" "%"
    for u in $users; do
      line="$(doveadm -f tab quota get -u "$u" 2>/dev/null | awk -F'\t' '$2=="STORAGE"{print $3, $4, $5}')"
      read -r used limit pct <<<"${line:-0 - 0}"
      [[ "$limit" == "-" || -z "$limit" ]] && limit="illimitata" || limit="$((limit / 1024)) MB"
      printf '%-40s %9s MB %12s %5s%%\n' "$u" "$(awk -v k="${used:-0}" 'BEGIN{printf "%.1f", k/1024}')" "$limit" "${pct:-0}"
    done ;;
  user-list)
    where=""; [[ -n "$a1" ]] && where="WHERE d.name='$a1'"
    mariadb -t "$DB" -e "SELECT u.email, u.quota_mb AS quota_mb, u.active AS attivo, u.created AS creato
      FROM virtual_users u JOIN virtual_domains d ON d.id=u.domain_id $where ORDER BY u.email" ;;

  alias-add)
    need "$a1"; need "$a2"
    [[ "$a1" == @* ]] && valid_domain "${a1#@}" || valid_email "$a1" || die "Origine non valida: $a1"
    valid_email "$a2" || die "Destinazione non valida: $a2"
    did="$(domain_id "${a1#*@}")"
    sql "INSERT INTO virtual_aliases (domain_id,source,destination) VALUES ($did,'$a1','$a2')"
    ok "Alias $a1 -> $a2 creato" ;;
  alias-del)
    need "$a1"; need "$a2"
    sql "DELETE FROM virtual_aliases WHERE source='$a1' AND destination='$a2'"; ok "Alias $a1 -> $a2 eliminato" ;;
  alias-list)
    where=""; [[ -n "$a1" ]] && where="WHERE d.name='$a1'"
    mariadb -t "$DB" -e "SELECT a.source AS origine, a.destination AS destinazione, a.active AS attivo
      FROM virtual_aliases a JOIN virtual_domains d ON d.id=a.domain_id $where ORDER BY a.source" ;;

  dns)
    need "$a1"; domain_id "$a1" >/dev/null
    print_mail_dns "$a1" "$(primary_ip)" ;;
  dkim-check)
    need "$a1"; dkim_enabled || die "DKIM non attivo"
    if opendkim-testkey -d "$a1" -s "$DKIM_SELECTOR" -k "$DKIM_DIR/keys/$a1/$DKIM_SELECTOR.private" -vvv; then
      ok "Record DKIM di $a1 corretto"
    else
      die "Record DKIM di $a1 mancante o diverso: controlla con 'mail-admin.sh dns $a1'"
    fi ;;

  help|-h|--help) usage 0 ;;
  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
