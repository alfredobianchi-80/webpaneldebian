#!/usr/bin/env bash
# =============================================================================
# 06-dns-server.sh - Server DNS autorevole (PowerDNS) con zone su MariaDB
# =============================================================================
# Uso:  sudo ./06-dns-server.sh
# Il server risponde solo per i domini (zone) che gestisce: non fa da DNS
# ricorsivo per altri. Zone e record si gestiscono con dns-admin.sh o dal
# pannello:
#   sudo ./dns-admin.sh zone-add esempio.it
#   sudo ./dns-admin.sh record-add esempio.it blog A 203.0.113.10
#
# Per usarlo, presso il registrar del dominio vanno indicati come nameserver
# i nomi in DNS_NS (con i record "glue" se sono dentro lo stesso dominio).
# Serve almeno un secondo nameserver su un'altra macchina: va indicato in
# DNS_SECONDARY_IPS, che può copiare le zone (AXFR) e riceve le notifiche.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"

require_root
require_debian
load_config

DNS_DB_NAME="${DNS_DB_NAME:-powerdns}"
DNS_DB_USER="${DNS_DB_USER:-pdns}"
DNS_TTL="${DNS_TTL:-3600}"
read -r -a NS_LIST <<<"${DNS_NS:-}"
[[ ${#NS_LIST[@]} -ge 1 ]] || die "Imposta DNS_NS in config/server.conf (es. \"ns1.esempio.it ns2.esempio.it\")"
for n in "${NS_LIST[@]}"; do valid_domain "$n" || die "Nome di nameserver non valido in DNS_NS: $n"; done
[[ ${#NS_LIST[@]} -ge 2 ]] || warn "DNS_NS ha un solo nameserver: i registrar ne chiedono almeno due"
HOSTMASTER="${DNS_HOSTMASTER:-hostmaster.${NS_LIST[0]#*.}}"
HOSTMASTER="${HOSTMASTER/@/.}"
valid_domain "$HOSTMASTER" || die "DNS_HOSTMASTER non valido: $HOSTMASTER"
[[ "$DNS_TTL" =~ ^[0-9]+$ && $DNS_TTL -ge 60 ]] || die "DNS_TTL non valido (minimo 60): $DNS_TTL"
SECONDARIES=()
for ip in ${DNS_SECONDARY_IPS:-}; do
  [[ "$ip" =~ ^[0-9a-fA-F.:/]+$ ]] || die "Indirizzo non valido in DNS_SECONDARY_IPS: $ip"
  SECONDARIES+=("$ip")
done

# -----------------------------------------------------------------------------
step "1/5 Pacchetti"
# -----------------------------------------------------------------------------
# Un altro servizio sulla porta 53 (es. systemd-resolved, bind9, dnsmasq) blocca PowerDNS
busy="$(ss -H -lntup 'sport = :53' 2>/dev/null | grep -v pdns_server | awk '{print $5, $7}' | head -n 3 || true)"
if [[ -n "$busy" ]]; then
  warn "La porta 53 è già in uso:"; echo "$busy" >&2
  if systemctl is-active --quiet systemd-resolved; then
    warn "systemd-resolved ascolta su 127.0.0.53: disattivo solo il suo listener"
    install -d /etc/systemd/resolved.conf.d
    printf '[Resolve]\nDNSStubListener=no\n' >/etc/systemd/resolved.conf.d/no-stub.conf
    systemctl restart systemd-resolved
  else
    die "Libera la porta 53 (ferma il servizio che la usa) e rilancia lo script"
  fi
fi
is_installed mariadb-server || apt_install mariadb-server mariadb-client
systemctl enable --now mariadb >/dev/null 2>&1
apt_install pdns-server pdns-backend-mysql bind9-dnsutils
ok "PowerDNS $(dpkg-query -W -f='${Version}' pdns-server | cut -d- -f1) installato"

# -----------------------------------------------------------------------------
step "2/5 Database $DNS_DB_NAME"
# -----------------------------------------------------------------------------
mariadb -e "CREATE DATABASE IF NOT EXISTS \`$DNS_DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
if [[ -z "$(mariadb -N -e "SHOW TABLES FROM \`$DNS_DB_NAME\` LIKE 'domains'")" ]]; then
  mariadb "$DNS_DB_NAME" </usr/share/pdns-backend-mysql/schema/schema.mysql.sql
  ok "Tabelle di PowerDNS create"
else
  info "Tabelle già presenti"
fi
DNS_DB_PASS="$(grep -oP '^gmysql-password=\K.*' /etc/powerdns/pdns.d/gmysql.conf 2>/dev/null || true)"
[[ -n "$DNS_DB_PASS" ]] || DNS_DB_PASS="$(random_password 32)"
mariadb <<SQL
CREATE USER IF NOT EXISTS '$DNS_DB_USER'@'localhost' IDENTIFIED BY '$DNS_DB_PASS';
CREATE USER IF NOT EXISTS '$DNS_DB_USER'@'127.0.0.1' IDENTIFIED BY '$DNS_DB_PASS';
ALTER USER '$DNS_DB_USER'@'localhost' IDENTIFIED BY '$DNS_DB_PASS';
ALTER USER '$DNS_DB_USER'@'127.0.0.1' IDENTIFIED BY '$DNS_DB_PASS';
GRANT SELECT, INSERT, UPDATE, DELETE ON \`$DNS_DB_NAME\`.* TO '$DNS_DB_USER'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON \`$DNS_DB_NAME\`.* TO '$DNS_DB_USER'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL
save_secret DNS_DB_PASSWORD "$DNS_DB_PASS"
ok "Utente $DNS_DB_USER pronto"

# -----------------------------------------------------------------------------
step "3/5 Configurazione PowerDNS"
# -----------------------------------------------------------------------------
# Il backend "bind" (file di zona) installato da Debian non serve
if [[ -f /etc/powerdns/pdns.d/bind.conf ]]; then
  backup_file /etc/powerdns/pdns.d/bind.conf
  rm -f /etc/powerdns/pdns.d/bind.conf
fi
cat >/etc/powerdns/pdns.d/gmysql.conf <<CONF
# Generato da 06-dns-server.sh
launch+=gmysql
gmysql-host=127.0.0.1
gmysql-port=3306
gmysql-dbname=$DNS_DB_NAME
gmysql-user=$DNS_DB_USER
gmysql-password=$DNS_DB_PASS
gmysql-dnssec=yes
CONF
chown root:pdns /etc/powerdns/pdns.d/gmysql.conf; chmod 640 /etc/powerdns/pdns.d/gmysql.conf

listen="0.0.0.0"
[[ -n "$(ip -6 addr show scope global 2>/dev/null)" ]] && listen="0.0.0.0, ::"
{
  echo "# Generato da 06-dns-server.sh - $(date '+%F %T')"
  echo "local-address=${DNS_LISTEN:-$listen}"
  echo "local-port=53"
  echo "# Solo DNS autorevole: nessuna risposta per domini non gestiti"
  echo "version-string=anonymous"
  echo "default-ttl=$DNS_TTL"
  echo "default-soa-content=${NS_LIST[0]}. $HOSTMASTER. 0 10800 3600 604800 3600"
  echo "primary=yes"
  echo "# Le zone vengono create direttamente nel database: senza la cache delle"
  echo "# zone il server le vede subito, senza riavvio"
  echo "zone-cache-refresh-interval=0"
  if [[ ${#SECONDARIES[@]} -gt 0 ]]; then
    echo "# DNS secondari: possono copiare le zone e ricevono le notifiche di modifica"
    echo "disable-axfr=no"
    echo "allow-axfr-ips=127.0.0.0/8,::1,$(IFS=,; echo "${SECONDARIES[*]}")"
    echo "also-notify=$(IFS=,; echo "${SECONDARIES[*]%/*}")"
  else
    echo "disable-axfr=yes"
  fi
} >/etc/powerdns/pdns.d/00-server-setup.conf
chmod 644 /etc/powerdns/pdns.d/00-server-setup.conf

systemctl enable pdns >/dev/null 2>&1
systemctl restart pdns || die "PowerDNS non si avvia: journalctl -u pdns"
sleep 1
systemctl is-active --quiet pdns || die "PowerDNS non è attivo: journalctl -u pdns"
ok "PowerDNS attivo su ${DNS_LISTEN:-$listen} porta 53"

# -----------------------------------------------------------------------------
step "4/5 Firewall"
# -----------------------------------------------------------------------------
if command -v ufw &>/dev/null && [[ "$(ufw status)" == *"Status: active"* ]]; then
  ufw allow 53/udp comment "DNS" >/dev/null
  ufw allow 53/tcp comment "DNS" >/dev/null
  ok "Porta 53 aperta (UDP e TCP)"
else
  info "ufw non attivo: nessuna regola aggiunta"
fi

# Pannello già installato: lo aggiorno, così compare la sezione DNS
if [[ -f /etc/systemd/system/server-panel.service ]]; then
  if bash "$BASE/panel/install-panel.sh" >/dev/null; then
    ok "Pannello aggiornato con la sezione DNS"
  else
    warn "Aggiornamento del pannello non riuscito: rilancia panel/install-panel.sh"
  fi
fi

# -----------------------------------------------------------------------------
step "5/5 Riepilogo"
# -----------------------------------------------------------------------------
ip4="${DNS_DEFAULT_IP:-$(primary_ip)}"
cat <<SUM

  Nameserver:  ${NS_LIST[*]}
  Questo server (${NS_LIST[0]}): $ip4
  Secondari:   ${SECONDARIES[*]:-nessuno (configura DNS_SECONDARY_IPS)}

  Creare una zona (con i record per siti e posta già presenti):
    sudo $BASE/dns-admin.sh zone-add esempio.it

  Poi, presso il registrar, imposta come nameserver ${NS_LIST[*]}.
  Se ${NS_LIST[0]} è dentro un dominio gestito qui, aggiungi anche il
  record glue ${NS_LIST[0]} -> $ip4.

SUM
ok "Script 6 completato. Log: $LOG_FILE"
