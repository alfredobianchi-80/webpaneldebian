#!/usr/bin/env bash
# =============================================================================
# lib/mail.sh - Funzioni DKIM (OpenDKIM) e record DNS per la posta
# =============================================================================

DKIM_DIR="${DKIM_DIR:-/etc/opendkim}"
DKIM_SELECTOR="${DKIM_SELECTOR:-mail}"
DKIM_KEY_BITS="${DKIM_KEY_BITS:-2048}"

dkim_enabled() { command -v opendkim-genkey &>/dev/null && [[ -f "$DKIM_DIR/key.table" ]]; }

# Genera (se manca) la chiave del dominio e lo aggiunge alle tabelle di OpenDKIM
dkim_add_domain() {
  local d="$1" kdir="$DKIM_DIR/keys/$1"
  if [[ ! -f "$kdir/$DKIM_SELECTOR.private" ]]; then
    install -d -m 750 -o opendkim -g opendkim "$kdir"
    opendkim-genkey -b "$DKIM_KEY_BITS" -h sha256 -r -d "$d" -s "$DKIM_SELECTOR" -D "$kdir"
    chown opendkim:opendkim "$kdir"/*; chmod 600 "$kdir/$DKIM_SELECTOR.private"
  fi
  dkim_del_domain "$d" nokeys
  echo "$DKIM_SELECTOR._domainkey.$d $d:$DKIM_SELECTOR:$kdir/$DKIM_SELECTOR.private" >>"$DKIM_DIR/key.table"
  echo "*@$d $DKIM_SELECTOR._domainkey.$d" >>"$DKIM_DIR/signing.table"
}

# Toglie il dominio dalle tabelle; con un secondo argomento conserva le chiavi
dkim_del_domain() {
  local d="$1" de="${1//./\\.}"
  sed -i "/^[^ ]*\._domainkey\.$de /d" "$DKIM_DIR/key.table"
  sed -i "/^\*@$de /d" "$DKIM_DIR/signing.table"
  [[ -n "${2:-}" ]] || rm -rf "${DKIM_DIR:?}/keys/$d"
}

dkim_reload() { systemctl reload-or-restart opendkim; }

# Valore del record TXT DKIM su una riga (senza virgolette)
dkim_txt_value() {
  local f="$DKIM_DIR/keys/$1/$DKIM_SELECTOR.txt"
  [[ -f "$f" ]] || return 1
  tr -d '\n' <"$f" | sed -E 's/^[^(]*\(//; s/\).*$//; s/"[[:space:]]*"//g; s/"//g; s/[[:space:]]+/ /g; s/^ //; s/ $//'
}

# Stampa i record DNS da creare per un dominio di posta
print_mail_dns() {
  local d="$1" ip="${2:-<ip-server>}" mailhost="${MAIL_HOSTNAME:-mail.$1}"
  local dmarc="v=DMARC1; p=${DMARC_POLICY:-none}; adkim=r; aspf=r"
  [[ -n "${DMARC_RUA:-}" ]] && dmarc="$dmarc; rua=mailto:$DMARC_RUA"
  echo
  echo "  Record DNS per $d"
  echo "  ------------------------------------------------------------------"
  echo "  $mailhost.   A     $ip          (una sola volta per il server)"
  echo "  $d.   MX    10 $mailhost."
  echo "  $d.   TXT   \"v=spf1 mx -all\""
  echo "  _dmarc.$d.   TXT   \"$dmarc\""
  if dkim_txt_value "$d" >/dev/null 2>&1; then
    echo "  $DKIM_SELECTOR._domainkey.$d.   TXT   (valore qui sotto)"
    echo
    dkim_txt_value "$d" | sed 's/^/    /'
  fi
  echo
  echo "  Reverse DNS (PTR) di $ip -> $mailhost, da chiedere al provider."
  echo
}
