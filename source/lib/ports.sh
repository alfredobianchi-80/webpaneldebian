#!/usr/bin/env bash
# =============================================================================
# lib/ports.sh - Porte dei siti diverse da 80 e 443
# =============================================================================
# Un sito può usare una porta propria al posto di 80 e 443, ma solo tra quelle ammesse
# in /etc/server-setup/web-ports (righe: porta TAB http|https), gestite con
# sys-admin.sh port-add e port-del. Ogni porta è HTTP oppure HTTPS per tutti i siti.
# Apache apre la porta (e il firewall con lei) solo finché un sito attivo la usa.
# Richiede lib/common.sh e lib/web.sh.

WEB_PORTS_FILE=/etc/server-setup/web-ports
PORTS_CONF=/etc/apache2/conf-available/server-setup-ports.conf
PORTS_LINK=/etc/apache2/conf-enabled/server-setup-ports.conf
PORTS_CERT=porte.invalid
# Porte che i browser rifiutano di aprire (elenco dello standard Fetch, da 1024 in su)
PORTS_BROWSER=" 1719 1720 1723 2049 3659 4045 4190 5060 5061 6000 6566 6665 6666 6667 6668 6669 6679 6697 10080 "

ports_all() { if [[ -f "$WEB_PORTS_FILE" ]]; then awk -F'\t' '$1 ~ /^[0-9]+$/ && $2 ~ /^https?$/' "$WEB_PORTS_FILE"; fi; }
# port_proto <porta>: http o https, vuoto se la porta non è ammessa
port_proto() { ports_all | awk -F'\t' -v p="$1" '$1 == p {print $2; exit}'; }

# port_problem <porta>: perché non si può ammettere, vuoto se va bene
port_problem() {
  local p="$1" lo hi m x
  [[ "$p" =~ ^[1-9][0-9]{3,4}$ && $p -ge 1024 && $p -le 65535 ]] || { echo "deve essere un numero da 1024 a 65535"; return; }
  [[ "$PORTS_BROWSER" != *" $p "* ]] || { echo "i browser non aprono questa porta"; return; }
  [[ $p != "${SSH_PORT:-22}" ]]      || { echo "è la porta di SSH"; return; }
  [[ $p != "${PANEL_PORT:-8085}" ]]  || { echo "è la porta del pannello"; return; }
  [[ $p != "${WEBMIN_PORT:-10000}" ]] || { echo "è la porta di Webmin"; return; }
  [[ $p != 3306 ]] || { echo "è la porta di MariaDB"; return; }
  read -r lo hi <<<"${FTP_PASSIVE_PORTS:-30000 30100}"
  if [[ "$lo" =~ ^[0-9]+$ && "$hi" =~ ^[0-9]+$ && $p -ge $lo && $p -le $hi ]]; then echo "è tra le porte passive di FTP ($lo-$hi)"; return; fi
  read -r lo hi </proc/sys/net/ipv4/ip_local_port_range || true
  if [[ "${lo:-}" =~ ^[0-9]+$ && $p -ge $lo && $p -le $hi ]]; then echo "è tra le porte che il sistema usa per i collegamenti in uscita ($lo-$hi)"; return; fi
  for m in "$SITES_META_DIR"/*.conf; do
    [[ -f "$m" ]] || continue
    if grep -q "^PROXY=\"$p\"$" "$m"; then echo "è usata dall'app del sito $(basename "$m" .conf)"; return; fi
  done
  # Anche i container fermi: ripartendo prenderebbero la porta
  if command -v docker &>/dev/null; then
    # shellcheck disable=SC2046
    x="$({ docker inspect -f '{{$n := .Name}}{{range $k, $v := .HostConfig.PortBindings}}{{range $v}}{{.HostPort}} {{$n}}{{"\n"}}{{end}}{{end}}' $(docker ps -aq 2>/dev/null) 2>/dev/null || true; } \
         | awk -v p="$p" '$1 == p {sub(/^\//, "", $2); print $2; exit}')"
    [[ -z "$x" ]] || { echo "è usata dal container $x"; return; }
    x="$({ bash "$BASE/docker-admin.sh" app-ports 2>/dev/null || true; } | awk -v p="$p" '$1+0 <= p+0 && p+0 <= $2+0 {print $3; exit}')"
    [[ -z "$x" ]] || { echo "è usata dall'app Docker $x"; return; }
  fi
  x="$(port_busy "$p")"
  [[ -z "$x" ]] || echo "è già usata da $x"
}
# port_busy <porta>: programma in ascolto, vuoto se è libera o se l'ha aperta Apache per i siti
port_busy() {
  local out
  if [[ -L "$PORTS_LINK" ]] && grep -qE "^Listen $1( |$)" "$PORTS_CONF" 2>/dev/null; then return 0; fi
  out="$(ss -Hltnp "sport = :$1" 2>/dev/null)"
  [[ -n "$out" ]] || return 0
  out="$(sed -n 's/.*users:(("\([^"]*\)".*/\1/p' <<<"$out" | head -n1)"
  echo "${out:-un altro programma}"
}

# ports_used [fqdn] [porta]: porte dei siti attivi; per il sito indicato vale la porta indicata
ports_used() {
  local m fq p
  {
    [[ -z "${2:-}" ]] || echo "$2"
    for m in "$SITES_META_DIR"/*.conf; do
      [[ -f "$m" ]] || continue
      fq="$(basename "$m" .conf)"
      [[ "$fq" != "${1:-}" ]] || continue
      p="$(site_meta_get "$fq" PORT)"
      if [[ -n "$p" && "$(site_meta_get "$fq" ENABLED)" != no ]]; then echo "$p"; fi
    done
  } | sort -un
}
# port_sites <porta>: siti che la usano, anche sospesi
port_sites() { local m; for m in "$SITES_META_DIR"/*.conf; do if [[ -f "$m" ]] && grep -q "^PORT=\"$1\"$" "$m"; then basename "$m" .conf; fi; done; }

# port_check <porta>: si può usare adesso per un sito?
port_check() {
  local x
  [[ "$1" =~ ^[0-9]{1,5}$ ]] || die "Porta non valida: $1"
  [[ -n "$(port_proto "$1")" ]] || die "La porta $1 non è tra quelle ammesse: aggiungila in Sistema, scheda Apache, o con sys-admin.sh port-add"
  x="$(port_busy "$1")"
  [[ -z "$x" ]] || die "La porta $1 è già usata da $x"
}

# ports_apply [fqdn] [porta]: scrive le porte da aprire. Da chiamare prima di reload_apache:
# i file sono salvati, quindi se Apache non riparte tornano quelli di prima.
ports_apply() {
  local p proto used
  used="$(ports_used "$@")"
  apache_guard "$PORTS_CONF" "$PORTS_LINK"
  if [[ -z "$used" ]]; then rm -f "$PORTS_LINK" "$PORTS_CONF"; return 0; fi
  {
    echo "# Generato da server-setup: porte dei siti diverse da 80 e 443. Non modificare a mano."
    for p in $used; do
      proto="$(port_proto "$p")"; [[ -n "$proto" ]] || die "La porta $p, usata da un sito, non è più tra quelle ammesse"
      echo
      echo "Listen $p$([[ $proto == http ]] || echo " https")"
      echo "# Nomi sconosciuti su questa porta: accesso negato"
      echo "<VirtualHost *:$p>"
      echo "    ServerName $PORTS_CERT"
      if [[ $proto == https ]]; then
        a2enmod -q ssl >/dev/null
        self_signed_cert "$PORTS_CERT" no "$PORTS_CERT" || true
        echo "    SSLEngine on"
        echo "    SSLCertificateFile    $(self_cert_dir "$PORTS_CERT")/cert.pem"
        echo "    SSLCertificateKeyFile $(self_cert_dir "$PORTS_CERT")/key.pem"
      fi
      echo "    <Location \"/\">"
      echo "        Require all denied"
      echo "    </Location>"
      echo "</VirtualHost>"
    done
  } >"$PORTS_CONF.tmp"
  mv -f "$PORTS_CONF.tmp" "$PORTS_CONF"
  ln -sfn ../conf-available/server-setup-ports.conf "$PORTS_LINK"
}

# ports_firewall [fqdn] [porta]: apre in ufw le porte in uso e chiude le altre, dopo reload_apache
ports_firewall() {
  local used p st
  command -v ufw &>/dev/null || return 0
  st="$(ufw status 2>/dev/null || true)"
  [[ "$st" == *"Status: active"* ]] || return 0
  used=" $(ports_used "$@" | xargs) "
  for p in $(sed -n 's/.*# Porta siti \([0-9]*\)$/\1/p' <<<"$st" | sort -un); do
    if [[ "$used" != *" $p "* ]]; then ufw_del_comment "Porta siti $p"; info "Porta $p chiusa nel firewall"; fi
  done
  for p in $used; do
    if ! grep -q "# Porta siti $p$" <<<"$st"; then ufw allow "$p/tcp" comment "Porta siti $p" >/dev/null; ok "Porta $p aperta nel firewall"; fi
  done
}
