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
#
# Protocolli (imap, pop3, smtp = invio autenticato; la ricezione è sempre attiva):
#   domain-protocols <dominio> [elenco|none]   mostra o imposta i protocolli del dominio
#                                              (es. imap,pop3,smtp)
#   user-protocols   <email> [esclusi|none]    mostra o imposta i protocolli esclusi per
#                                              la casella (es. pop3,smtp)
#
# Risponditore automatico (periodi con data e ora, regole per mittente):
#   autoreply-list   <email> [--tsv]          periodi e regole
#   autoreply-show   <email> <id>             periodo con le regole (formato per il pannello)
#   autoreply-save   <email> [id]             crea (o sostituisce) un periodo leggendo da stdin:
#        prima riga:  INIZIO<TAB>FINE<TAB>first|all    (date "AAAA-MM-GG HH:MM", ora del server;
#                     first = una risposta per mittente nel periodo, all = a ogni email)
#        altre righe: MITTENTE<TAB>OGGETTO in base64 ("-" = oggetto originale)<TAB>TESTO in base64
#                     MITTENTE: io@miaposta.it | @miaposta.it (anche sottodomini) | *.it | *
#   autoreply-del    <email> <id>             elimina un periodo
#   autoreply-apply  [email]                  rigenera lo script Sieve (tutte le caselle se vuoto)
#
# Avvisi di spazio (messaggio inviato alla casella stessa quando supera una soglia):
#   domain-quota-alerts <dominio> [quasi_piena piena]   mostra o imposta le soglie in % della
#                                             quota (0 = nessun avviso; predefinite 80 e 95)
#   quota-notify     [--dry-run]              controlla le caselle e invia gli avvisi (lo lancia
#                                             il timer mail-quota-notify ogni 10 minuti)
#   quota-notice     <email>                  ultimo avviso inviato alla casella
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

usage() { sed -n '3,/^# =====/{/^# =====/d;s/^# \{0,1\}//;p}' "$0"; exit "${1:-0}"; }
sql()   { mariadb -N -B "$DB" -e "$1"; }

valid_domain() { [[ "$1" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$ ]]; }
valid_email()  {
  # La parte locale non deve iniziare/finire con un carattere speciale né contenere
  # "..": diventa una cartella sotto /var/vmail/<dominio>/, e ".."/"." farebbero
  # uscire dal percorso previsto.
  local l="${1%@*}" d="${1#*@}"
  [[ "$1" == *@* && "$l" =~ ^[a-z0-9]([a-z0-9._%+-]*[a-z0-9])?$ && "$l" != *..* \
     && "$d" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$ ]]
}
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
TSV=no; args=()
for a in "$@"; do if [[ "$a" == --tsv ]]; then TSV=yes; else args+=("$a"); fi; done
set -- "${args[@]}"
a1="${1:-}"; a1="${a1,,}"
a2="${2:-}"; a2="${a2,,}"
# Gli argomenti finiscono in query SQL: ammessi solo caratteri da indirizzo email (e la virgola degli elenchi)
for a in "$a1" "$a2"; do
  [[ -z "$a" || "$a" =~ ^[a-z0-9._%+@,-]+$ ]] || die "Carattere non ammesso in: $a"
done

PROTOCOLS="imap pop3 smtp"
# Elenco di protocolli normalizzato (imap,pop3,smtp nell'ordine standard); "none" = nessuno
proto_list() {
  local in="$1" p out=()
  [[ "$in" == none ]] && { echo ""; return; }
  for p in ${in//,/ }; do [[ " $PROTOCOLS " == *" $p "* ]] || die "Protocollo sconosciuto: $p (ammessi: ${PROTOCOLS// /, })"; done
  for p in $PROTOCOLS; do [[ ",$in," == *",$p,"* ]] && out+=("$p"); done
  local IFS=,; echo "${out[*]}"
}
user_id() {
  local id; id="$(sql "SELECT id FROM virtual_users WHERE email='$1'")"
  [[ -n "$id" ]] || die "$1 non esiste"
  echo "$id"
}
need_quota_schema() {
  [[ -n "$(sql "SELECT 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB' AND TABLE_NAME='quota_notices'")" ]] \
    || die "Database della posta da aggiornare: rilancia 03-mail-server.sh"
}
need_schema() {
  [[ -n "$(sql "SELECT 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB' AND TABLE_NAME='autoreply_rules'")" ]] \
    || die "Database della posta da aggiornare: rilancia 03-mail-server.sh"
}

# ---------- Avvisi di spazio delle caselle ----------------------------------
# quota_message <email> <livello 1|2> <percentuale> <usato KB> <quota KB>
quota_message() {
  local email="$1" level="$2" pct="$3" used="$4" limit="$5" dom="${1#*@}" subj
  local mb_used mb_limit
  mb_used="$(awk -v k="$used" 'BEGIN{printf "%.1f", k/1024}')"; mb_used="${mb_used/./,}"; mb_limit="$(awk -v k="$limit" 'BEGIN{printf "%.0f", k/1024}')"
  if [[ $level == 2 ]]; then subj="Casella piena: $pct% dello spazio utilizzato"
  else subj="Casella quasi piena: $pct% dello spazio utilizzato"; fi
  printf 'From: Server di posta <postmaster@%s>\r\n' "$dom"
  printf 'To: <%s>\r\n' "$email"
  printf 'Subject: %s\r\n' "$subj"
  printf 'Date: %s\r\n' "$(LC_ALL=C date -R)"
  printf 'Message-ID: <quota-%s-%s@%s>\r\n' "$(date +%s)" "$RANDOM" "$dom"
  printf 'Auto-Submitted: auto-generated\r\nMIME-Version: 1.0\r\n'
  printf 'Content-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n'
  {
    echo "La casella $email ha raggiunto il $pct% dello spazio disponibile:"
    echo "$mb_used MB usati su $mb_limit MB."
    echo
    if [[ $level == 2 ]]; then
      echo "La casella è piena o quasi: quando lo spazio finisce i nuovi messaggi vengono"
      echo "rifiutati e il mittente riceve un avviso di mancata consegna."
      echo
    fi
    echo "Per liberare spazio elimina i messaggi che non servono più, svuota il Cestino"
    echo "e la cartella della posta indesiderata, oppure chiedi all'amministratore di"
    echo "aumentare la quota della casella."
    echo
    echo "Questo è un messaggio automatico: non rispondere."
  } | sed 's/$/\r/'
}
# Consegna l'avviso anche se la casella ha superato la quota
quota_deliver() {
  local email="$1" opt
  case "$(dovecot --version 2>/dev/null)" in
    2.3*) opt="plugin/quota=count:Casella:noenforcing" ;;
    *)    opt="quota_enforce=no" ;;
  esac
  /usr/lib/dovecot/dovecot-lda -e -d "$email" -f "postmaster@${email#*@}" -o "$opt"
}

# ---------- Risponditore automatico (Sieve) ----------------------------------
# Stringa Sieve tra virgolette
sieve_str() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$s"; }
# Testo scritto dall'utente: con l'estensione variables "${" verrebbe espanso, quindi
# diventa "${dollaro}{" (la variabile dollaro vale "$")
sieve_txt() { local s="${1//\$\{/\$\{dollaro\}\{}"; sieve_str "$s"; }
# Mittente scritto dall'utente -> tipo<TAB>valore
parse_sender() {
  local m="${1,,}" v
  m="${m//[[:space:]]/}"
  if [[ -z "$m" || "$m" == "*" ]]; then printf 'all\t*\n'
  elif [[ "$m" =~ ^\*\.([a-z0-9-]+(\.[a-z0-9-]+)*)$ ]]; then printf 'tld\t%s\n' "${BASH_REMATCH[1]}"
  elif [[ "$m" == @* ]] && v="${m#@}" && valid_domain "$v"; then printf 'domain\t%s\n' "$v"
  elif valid_email "$m"; then printf 'address\t%s\n' "$m"
  else return 1; fi
}
sender_label() {
  case "$1" in all) echo "*" ;; tld) echo "*.$2" ;; domain) echo "@$2" ;; *) echo "$2" ;; esac
}
# Scrive (o toglie) lo script Sieve della casella
autoreply_apply() {
  local email="$1" uid dom loc home f now
  uid="$(user_id "$email")"; dom="${email#*@}"; loc="${email%@*}"
  home="$VMAIL_DIR/$dom/$loc"; f="$home/sieve/autoreply.sieve"
  now="$(date +%s)"
  local -a periods=()
  mapfile -t periods < <(sql "SELECT id, UNIX_TIMESTAMP(start_at), UNIX_TIMESTAMP(end_at), mode FROM autoreply_periods
                               WHERE user_id=$uid AND end_at > NOW() ORDER BY start_at")
  if [[ ${#periods[@]} -eq 0 ]]; then
    rm -f "$home/.dovecot.sieve" "$f" "${f%.sieve}.svbin"
    return 0
  fi
  local addrs a; addrs="$(sieve_str "$email")"
  while read -r a; do [[ -n "$a" ]] && addrs+=", $(sieve_str "$a")"; done \
    < <(sql "SELECT DISTINCT source FROM virtual_aliases WHERE destination='$email' AND active=1 AND source NOT LIKE '@%'")
  install -d -m 700 -o vmail -g vmail "$home" "$home/sieve"
  # File temporaneo con nome casuale (mktemp usa O_EXCL): evito che un nome fisso
  # tipo .tmp, già presente come link simbolico nella cartella della casella, faccia
  # scrivere a root fuori posto.
  local tmp; tmp="$(mktemp "$home/sieve/.autoreply.XXXXXX")"
  {
    echo "# Risponditore automatico di $email"
    echo "# Generato da mail-admin.sh il $(date '+%F %T'): non modificare a mano, usa il pannello o mail-admin.sh"
    echo 'require ["vacation", "vacation-seconds", "date", "relational", "envelope", "variables"];'
    echo 'set "dollaro" "$";'
    echo '# Oggetto del messaggio ricevuto, per le risposte senza oggetto proprio ("Re: ...")'
    echo 'set "oggetto" "";'
    # shellcheck disable=SC2016
    echo 'if header :matches "subject" "*" { set "oggetto" "${1}"; }'
    local first=yes line id st en mode s e days period_opts kw
    for line in "${periods[@]}"; do
      IFS=$'\t' read -r id st en mode <<<"$line"
      s="$(date -u -d "@$st" +%FT%T)"; e="$(date -u -d "@$en" +%FT%T)"
      if [[ $mode == all ]]; then period_opts=":seconds 0"
      else days=$(( (en - st) / 86400 + 2 )); (( days > 3650 )) && days=3650; period_opts=":days $days"; fi
      kw=elsif; [[ $first == yes ]] && kw=if; first=no
      echo
      echo "# Periodo $id: $(date -d "@$st" '+%F %H:%M') - $(date -d "@$en" '+%F %H:%M') (ora del server)"
      echo "$kw allof(currentdate :zone \"+0000\" :value \"ge\" \"iso8601\" \"$s\","
      echo "         currentdate :zone \"+0000\" :value \"lt\" \"iso8601\" \"$e\") {"
      local rfirst=yes rline type pat subj body cond rkw
      while IFS=$'\t' read -r type pat subj body; do
        [[ -n "$type" ]] || continue
        [[ "$subj" == - ]] && subj="" || subj="$(base64 -d <<<"$subj" 2>/dev/null | tr -d '\r\n')"
        body="$(base64 -d <<<"$body" 2>/dev/null | tr -d '\r')"
        case "$type" in
          address) cond="envelope :all :comparator \"i;ascii-casemap\" :is \"from\" $(sieve_str "$pat")" ;;
          domain)  cond="anyof(envelope :domain :comparator \"i;ascii-casemap\" :is \"from\" $(sieve_str "$pat"), envelope :domain :comparator \"i;ascii-casemap\" :matches \"from\" $(sieve_str "*.$pat"))" ;;
          tld)     cond="envelope :domain :comparator \"i;ascii-casemap\" :matches \"from\" $(sieve_str "*.$pat")" ;;
          *)       cond="" ;;
        esac
        if [[ -z "$cond" ]]; then
          if [[ $rfirst == yes ]]; then rkw="  if true"; else rkw="  else"; fi
          echo "$rkw {"
        else
          if [[ $rfirst == yes ]]; then rkw="  if"; else rkw="  elsif"; fi
          echo "$rkw $cond {"
        fi
        # :handle diverso per ogni periodo, inizio e modalità: l'elenco dei mittenti già serviti riparte da zero
        printf '    vacation %s :handle %s :from %s :addresses [%s]' "$period_opts" "$(sieve_str "p$id-$st-$mode")" "$(sieve_str "$email")" "$addrs"
        # shellcheck disable=SC2016
        if [[ -n "$subj" ]]; then printf ' :subject %s' "$(sieve_txt "$subj")"; else printf ' :subject "Re: ${oggetto}"'; fi
        printf '\n      %s;\n  }\n' "$(sieve_txt "$body")"
        rfirst=no
        [[ -z "$cond" ]] && break   # la regola generica è sempre l'ultima
      done < <(sql "SELECT match_type, pattern, IF(subject='','-',REPLACE(TO_BASE64(subject),'\n','')), REPLACE(TO_BASE64(body),'\n','')
                    FROM autoreply_rules WHERE period_id=$id
                    ORDER BY FIELD(match_type,'address','domain','tld','all'),
                             LENGTH(pattern)-LENGTH(REPLACE(pattern,'.','')) DESC, id")
      echo "}"
    done
  } >"$tmp"
  chown vmail:vmail "$tmp"; chmod 600 "$tmp"; mv -f "$tmp" "$f"
  local out
  # sievec come root (deve leggere la configurazione di Dovecot), poi il compilato passa a vmail
  if ! out="$(sievec "$f" 2>&1)"; then
    rm -f "$home/.dovecot.sieve"
    die "Script del risponditore non valido: $out"
  fi
  chown vmail:vmail "${f%.sieve}.svbin" 2>/dev/null || true
  ln -sfn sieve/autoreply.sieve "$home/.dovecot.sieve"
  chown -h vmail:vmail "$home/.dovecot.sieve"
}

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
    mariadb -t "$DB" -e "SELECT d.name AS dominio, d.active AS attivo, d.protocols AS protocolli,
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
    sql "UPDATE virtual_users SET active=$v WHERE email='$a1'"
    # Disattivando, chiudo subito le sessioni già aperte (prima restavano collegate)
    [[ $cmd == user-disable ]] && doveadm kick "$a1" >/dev/null 2>&1 || true
    ok "$a1: attivo=$v" ;;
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
    mariadb -t "$DB" -e "SELECT u.email, u.quota_mb AS quota_mb, u.active AS attivo, u.deny_protocols AS esclusi, u.created AS creato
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

  domain-protocols)
    need "$a1"; did="$(domain_id "$a1")"
    if [[ -n "$a2" ]]; then
      list="$(proto_list "$a2")"
      sql "UPDATE virtual_domains SET protocols='$list' WHERE id=$did"
      ok "$a1: protocolli ${list:-nessuno}"
    else
      sql "SELECT protocols FROM virtual_domains WHERE id=$did"
    fi ;;
  user-protocols)
    need "$a1"; uid="$(user_id "$a1")"
    if [[ -n "$a2" ]]; then
      list="$(proto_list "$a2")"
      sql "UPDATE virtual_users SET deny_protocols='$list' WHERE id=$uid"
      ok "$a1: protocolli esclusi ${list:-nessuno}"
    fi
    IFS=$'\t' read -r dp up < <(sql "SELECT d.protocols, u.deny_protocols FROM virtual_users u JOIN virtual_domains d ON d.id=u.domain_id WHERE u.id=$uid")
    eff=(); for p in $PROTOCOLS; do [[ ",$dp," == *",$p,"* && ",$up," != *",$p,"* ]] && eff+=("$p"); done
    if [[ $TSV == yes ]]; then printf '%s\t%s\t%s\n' "${dp:--}" "${up:--}" "$(IFS=,; echo "${eff[*]:--}")"
    elif [[ -z "$a2" ]]; then
      echo "Dominio:  ${dp:-nessuno}"; echo "Esclusi:  ${up:-nessuno}"; echo "Attivi:   $(IFS=,; echo "${eff[*]:-nessuno}")"
    fi ;;

  autoreply-list)
    need "$a1"; need_schema; uid="$(user_id "$a1")"
    while IFS=$'\t' read -r id st en mode state n; do
      [[ -n "$id" ]] || continue
      if [[ $TSV == yes ]]; then printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$st" "$en" "$mode" "$state" "$n"
      else
        printf 'Periodo %s: %s -> %s  [%s, %s]\n' "$id" "$st" "$en" "$([[ $mode == all ]] && echo "a ogni email" || echo "solo alla prima email")" "$state"
        while IFS=$'\t' read -r type pat subj; do
          printf '   %-28s oggetto: %s\n' "$(sender_label "$type" "$pat")" "${subj:-Re: <oggetto originale>}"
        done < <(sql "SELECT match_type, pattern, subject FROM autoreply_rules WHERE period_id=$id
                      ORDER BY FIELD(match_type,'address','domain','tld','all'), id")
      fi
    done < <(sql "SELECT p.id, DATE_FORMAT(p.start_at,'%Y-%m-%d %H:%i'), DATE_FORMAT(p.end_at,'%Y-%m-%d %H:%i'), p.mode,
                  IF(p.end_at <= NOW(), 'concluso', IF(p.start_at <= NOW(), 'attivo', 'programmato')),
                  (SELECT COUNT(*) FROM autoreply_rules r WHERE r.period_id=p.id)
                  FROM autoreply_periods p WHERE p.user_id=$uid ORDER BY p.start_at") ;;

  autoreply-show)
    need "$a1"; need "$a2"; need_schema; uid="$(user_id "$a1")"
    [[ "$a2" =~ ^[0-9]+$ ]] || die "Periodo non valido: $a2"
    row="$(sql "SELECT id, DATE_FORMAT(start_at,'%Y-%m-%d %H:%i'), DATE_FORMAT(end_at,'%Y-%m-%d %H:%i'), mode FROM autoreply_periods WHERE id=$a2 AND user_id=$uid")"
    [[ -n "$row" ]] || die "Periodo $a2 non trovato per $a1"
    printf 'period\t%s\n' "$row"
    while IFS=$'\t' read -r type pat subj body; do
      printf 'rule\t%s\t%s\t%s\n' "$(sender_label "$type" "$pat")" "$subj" "$body"
    done < <(sql "SELECT match_type, pattern, IF(subject='','-',REPLACE(TO_BASE64(subject),'\n','')), REPLACE(TO_BASE64(body),'\n','')
                  FROM autoreply_rules WHERE period_id=$a2 ORDER BY FIELD(match_type,'address','domain','tld','all'), id") ;;

  autoreply-save)
    need "$a1"; need_schema; uid="$(user_id "$a1")"
    pid=""; if [[ -n "$a2" ]]; then
      [[ "$a2" =~ ^[0-9]+$ && -n "$(sql "SELECT id FROM autoreply_periods WHERE id=$a2 AND user_id=$uid")" ]] || die "Periodo $a2 non trovato per $a1"
      pid="$a2"
    fi
    IFS=$'\t' read -r start end mode || die "Dati mancanti: prima riga INIZIO<TAB>FINE<TAB>first|all"
    re_dt='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$'
    [[ "$start" =~ $re_dt ]] && date -d "$start" &>/dev/null || die "Data di inizio non valida: $start (AAAA-MM-GG HH:MM)"
    [[ "$end" =~ $re_dt ]] && date -d "$end" &>/dev/null || die "Data di fine non valida: $end (AAAA-MM-GG HH:MM)"
    (( $(date -d "$end" +%s) > $(date -d "$start" +%s) )) || die "La fine deve essere dopo l'inizio"
    [[ "$mode" =~ ^(first|all)$ ]] || die "Modalità non valida: $mode (first o all)"
    overlap="$(sql "SELECT CONCAT(DATE_FORMAT(start_at,'%d/%m/%Y %H:%i'),' - ',DATE_FORMAT(end_at,'%d/%m/%Y %H:%i'))
                    FROM autoreply_periods WHERE user_id=$uid AND id<>${pid:-0}
                    AND start_at < '$end' AND end_at > '$start' LIMIT 1")"
    [[ -z "$overlap" ]] || die "Il periodo si sovrappone a quello del $overlap"
    rules=(); seen=" "
    while IFS=$'\t' read -r sender subj body; do
      [[ -n "$sender$subj$body" ]] || continue
      [[ "$subj" == - ]] && subj=""
      [[ "$subj$body" =~ ^[A-Za-z0-9+/=]*$ ]] || die "Oggetto e testo devono essere in base64"
      parsed="$(parse_sender "$sender")" || die "Mittente non valido: $sender (es. io@miaposta.it, @miaposta.it, *.it, *)"
      key="${parsed//$'\t'/:}"
      [[ "$seen" != *" $key "* ]] || die "Mittente ripetuto nello stesso periodo: $sender"
      seen+="$key "
      s_txt="$(base64 -d <<<"$subj" 2>/dev/null)" || die "Oggetto non valido"
      b_txt="$(base64 -d <<<"$body" 2>/dev/null)" || die "Testo non valido"
      [[ ${#s_txt} -le 200 ]] || die "Oggetto troppo lungo (massimo 200 caratteri)"
      [[ -n "${b_txt//[[:space:]]/}" ]] || die "Manca il testo della risposta per $sender"
      [[ ${#b_txt} -le 20000 ]] || die "Testo troppo lungo (massimo 20000 caratteri)"
      rules+=("${parsed}"$'\t'"${subj:--}"$'\t'"$body")
    done
    [[ ${#rules[@]} -ge 1 ]] || die "Serve almeno una regola (mittente e testo della risposta)"
    [[ ${#rules[@]} -le 30 ]] || die "Al massimo 30 regole per periodo"
    q="START TRANSACTION;"
    if [[ -n "$pid" ]]; then
      q+="UPDATE autoreply_periods SET start_at='$start', end_at='$end', mode='$mode' WHERE id=$pid;
          DELETE FROM autoreply_rules WHERE period_id=$pid; SET @p=$pid;"
    else
      q+="INSERT INTO autoreply_periods (user_id,start_at,end_at,mode) VALUES ($uid,'$start','$end','$mode'); SET @p=LAST_INSERT_ID();"
    fi
    for r in "${rules[@]}"; do
      IFS=$'\t' read -r type pat subj body <<<"$r"
      [[ "$subj" == - ]] && subj=""
      q+="INSERT INTO autoreply_rules (period_id,match_type,pattern,subject,body)
          VALUES (@p,'$type','$pat',CONVERT(FROM_BASE64('$subj') USING utf8mb4),CONVERT(FROM_BASE64('$body') USING utf8mb4));"
    done
    q+="COMMIT; SELECT @p;"
    pid="$(sql "$q" | tail -n1)"
    autoreply_apply "$a1"
    ok "Periodo $pid del risponditore di $a1 salvato ($start - $end)" ;;

  autoreply-del)
    need "$a1"; need "$a2"; need_schema; uid="$(user_id "$a1")"
    [[ "$a2" =~ ^[0-9]+$ && -n "$(sql "SELECT id FROM autoreply_periods WHERE id=$a2 AND user_id=$uid")" ]] || die "Periodo $a2 non trovato per $a1"
    sql "DELETE FROM autoreply_periods WHERE id=$a2"
    autoreply_apply "$a1"
    ok "Periodo $a2 del risponditore di $a1 eliminato" ;;

  autoreply-apply)
    need_schema
    if [[ -n "$a1" ]]; then autoreply_apply "$a1"; ok "Risponditore di $a1 aggiornato"
    else
      for u in $(sql "SELECT DISTINCT u.email FROM virtual_users u JOIN autoreply_periods p ON p.user_id=u.id"); do autoreply_apply "$u"; done
      ok "Risponditori aggiornati"
    fi ;;

  domain-quota-alerts)
    need "$a1"; need_quota_schema; did="$(domain_id "$a1")"
    if [[ -n "$a2" ]]; then
      full="${3:-}"
      [[ "$a2" =~ ^[0-9]{1,3}$ && "$full" =~ ^[0-9]{1,3}$ && $a2 -le 100 && $full -le 100 ]] \
        || die "Soglie non valide: servono due percentuali da 0 a 100 (0 = nessun avviso)"
      [[ $a2 -eq 0 || $full -eq 0 || $a2 -lt $full ]] || die "La soglia di casella quasi piena deve essere minore di quella di casella piena"
      sql "UPDATE virtual_domains SET quota_warn_pct=$a2, quota_full_pct=$full WHERE id=$did"
      ok "$a1: avviso di casella quasi piena $( ((a2)) && echo "al $a2%" || echo "disattivato"), di casella piena $( ((full)) && echo "al $full%" || echo "disattivato")"
    else
      sql "SELECT quota_warn_pct, quota_full_pct FROM virtual_domains WHERE id=$did"
    fi ;;
  quota-notice)
    need "$a1"; need_quota_schema; uid="$(user_id "$a1")"
    r="$(sql "SELECT level, sent_level, pct, IFNULL(DATE_FORMAT(notified_at,'%Y-%m-%d %H:%i'),'-') FROM quota_notices WHERE user_id=$uid")"
    echo "${r:-0	0	0	-}" ;;
  quota-notify)
    need_quota_schema
    dry=no; [[ " $* " == *" --dry-run "* ]] && dry=yes
    # Caselle senza quota o disattivate: nessun avviso in sospeso
    sql "DELETE n FROM quota_notices n JOIN virtual_users u ON u.id=n.user_id WHERE u.quota_mb=0 OR u.active=0" || true
    sent=0
    while IFS=$'\t' read -r uid email warn full cur; do
      [[ -n "$uid" ]] || continue
      used=""; limit=""
      read -r used limit < <(doveadm -f tab quota get -u "$email" 2>/dev/null | awk -F'\t' '$2=="STORAGE" && $4!="-"{print $3, $4; exit}') || true
      [[ -n "${limit:-}" && "$limit" -gt 0 ]] || continue
      pct=$(( used * 100 / limit ))
      level=0
      if (( full > 0 && pct >= full )); then level=2
      elif (( warn > 0 && pct >= warn )); then level=1; fi
      if (( level > cur )); then
        if [[ $dry == yes ]]; then echo "$email: $pct% - invierei l'avviso di livello $level"; continue; fi
        if quota_message "$email" "$level" "$pct" "$used" "$limit" | quota_deliver "$email"; then
          sql "INSERT INTO quota_notices (user_id,level,sent_level,pct,notified_at) VALUES ($uid,$level,$level,$pct,NOW())
               ON DUPLICATE KEY UPDATE level=$level, sent_level=$level, pct=$pct, notified_at=NOW()"
          info "$email: $pct% della quota, inviato l'avviso di casella $([[ $level == 2 ]] && echo piena || echo 'quasi piena')"
          sent=$((sent + 1))
        else
          warn "$email: avviso non consegnato"
        fi
      elif (( level < cur )) && [[ $dry == no ]]; then
        # Spazio liberato: al prossimo superamento della soglia l'avviso parte di nuovo
        sql "UPDATE quota_notices SET level=$level WHERE user_id=$uid"
      fi
    done < <(sql "SELECT u.id, u.email, d.quota_warn_pct, d.quota_full_pct, IFNULL(n.level,0)
                  FROM virtual_users u JOIN virtual_domains d ON d.id=u.domain_id
                  LEFT JOIN quota_notices n ON n.user_id=u.id
                  WHERE u.active=1 AND d.active=1 AND u.quota_mb>0 ORDER BY u.email")
    [[ $dry == yes ]] || ok "Controllo dello spazio completato, avvisi inviati: $sent" ;;

  help|-h|--help) usage 0 ;;
  *) warn "Comando sconosciuto: $cmd"; usage 1 ;;
esac
