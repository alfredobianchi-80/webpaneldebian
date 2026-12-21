#!/usr/bin/env bash
# =============================================================================
# 03-mail-server.sh - Postfix + Dovecot con domini e caselle su MariaDB
# =============================================================================
# Uso:  sudo ./03-mail-server.sh
# Gestione domini/utenti/alias:  sudo ./mail-admin.sh help
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"
# shellcheck source=lib/mail.sh
source "$BASE/lib/mail.sh"

require_root
require_debian
load_config

MAIL_HOSTNAME="${MAIL_HOSTNAME:?MAIL_HOSTNAME non impostato}"
MAIL_DB_NAME="${MAIL_DB_NAME:-mailserver}"
MAIL_DB_USER="${MAIL_DB_USER:-mailuser}"
VMAIL_DIR="${VMAIL_DIR:-/var/vmail}"
VMAIL_UID="${VMAIL_UID:-5000}"
MSG_LIMIT=$(( ${MESSAGE_SIZE_LIMIT_MB:-50} * 1024 * 1024 ))
PF_MYSQL=/etc/postfix/mysql
valid_domain "$MAIL_HOSTNAME" || die "MAIL_HOSTNAME non valido: $MAIL_HOSTNAME"

# -----------------------------------------------------------------------------
step "1/9 Pacchetti"
# -----------------------------------------------------------------------------
debconf-set-selections <<SEL
postfix postfix/main_mailer_type select Internet Site
postfix postfix/mailname string $MAIL_HOSTNAME
SEL
echo "$MAIL_HOSTNAME" >/etc/mailname
is_installed mariadb-server || apt_install mariadb-server mariadb-client
systemctl enable --now mariadb >/dev/null 2>&1

# dovecot-pop3d sempre installato: POP3 si attiva per dominio e per casella
# dovecot-sieve: risponditore automatico (Sieve "vacation") alla consegna
pkgs=(postfix postfix-mysql dovecot-core dovecot-imapd dovecot-pop3d dovecot-lmtpd dovecot-mysql dovecot-sieve ssl-cert)
apt_install "${pkgs[@]}"
DOVECOT_VER="$(dovecot --version | awk '{print $1}')"; DOVECOT_VER="${DOVECOT_VER%%-*}"
ok "Postfix $(postconf -h mail_version) e Dovecot $DOVECOT_VER installati"

# -----------------------------------------------------------------------------
step "2/9 Database $MAIL_DB_NAME"
# -----------------------------------------------------------------------------
mariadb <<SQL
CREATE DATABASE IF NOT EXISTS \`$MAIL_DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE \`$MAIL_DB_NAME\`;
CREATE TABLE IF NOT EXISTS virtual_domains (
  id       INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  name     VARCHAR(255) NOT NULL UNIQUE,
  active   TINYINT(1) NOT NULL DEFAULT 1,
  created  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;
CREATE TABLE IF NOT EXISTS virtual_users (
  id        INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  domain_id INT UNSIGNED NOT NULL,
  email     VARCHAR(255) NOT NULL UNIQUE,
  password  VARCHAR(255) NOT NULL,
  quota_mb  INT UNSIGNED NOT NULL DEFAULT 0 COMMENT '0 = illimitata',
  active    TINYINT(1) NOT NULL DEFAULT 1,
  created   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (domain_id) REFERENCES virtual_domains(id) ON DELETE CASCADE
) ENGINE=InnoDB;
CREATE TABLE IF NOT EXISTS virtual_aliases (
  id          INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  domain_id   INT UNSIGNED NOT NULL,
  source      VARCHAR(255) NOT NULL,
  destination VARCHAR(255) NOT NULL,
  active      TINYINT(1) NOT NULL DEFAULT 1,
  created     DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE KEY src_dst (source, destination),
  FOREIGN KEY (domain_id) REFERENCES virtual_domains(id) ON DELETE CASCADE
) ENGINE=InnoDB;
-- Installazioni precedenti alla gestione delle quote
ALTER TABLE virtual_users ADD COLUMN IF NOT EXISTS
  quota_mb INT UNSIGNED NOT NULL DEFAULT 0 COMMENT '0 = illimitata' AFTER password;
-- Protocolli: quelli attivi per il dominio e quelli esclusi per la singola casella
-- (imap, pop3, smtp = invio con autenticazione; la ricezione è sempre attiva)
ALTER TABLE virtual_domains ADD COLUMN IF NOT EXISTS
  protocols VARCHAR(64) NOT NULL DEFAULT 'imap,pop3,smtp' AFTER name;
ALTER TABLE virtual_users ADD COLUMN IF NOT EXISTS
  deny_protocols VARCHAR(64) NOT NULL DEFAULT '' AFTER quota_mb;
-- Avvisi di casella quasi piena e piena: soglie in % della quota (0 = nessun avviso)
ALTER TABLE virtual_domains ADD COLUMN IF NOT EXISTS
  quota_warn_pct TINYINT UNSIGNED NOT NULL DEFAULT 80 COMMENT 'avviso casella quasi piena, % (0 = no)' AFTER protocols;
ALTER TABLE virtual_domains ADD COLUMN IF NOT EXISTS
  quota_full_pct TINYINT UNSIGNED NOT NULL DEFAULT 95 COMMENT 'avviso casella piena, % (0 = no)' AFTER quota_warn_pct;
-- Ultimo avviso inviato per casella (level 0 = nessuno, 1 = quasi piena, 2 = piena)
CREATE TABLE IF NOT EXISTS quota_notices (
  user_id     INT UNSIGNED NOT NULL PRIMARY KEY,
  level       TINYINT UNSIGNED NOT NULL DEFAULT 0 COMMENT 'soglia superata ora',
  sent_level  TINYINT UNSIGNED NOT NULL DEFAULT 0 COMMENT 'tipo dell ultimo avviso inviato',
  pct         SMALLINT UNSIGNED NOT NULL DEFAULT 0 COMMENT '% al momento dell ultimo avviso',
  notified_at DATETIME NULL,
  FOREIGN KEY (user_id) REFERENCES virtual_users(id) ON DELETE CASCADE
) ENGINE=InnoDB;
-- Risponditore automatico: periodi (orari del server) e regole per mittente
CREATE TABLE IF NOT EXISTS autoreply_periods (
  id       INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id  INT UNSIGNED NOT NULL,
  start_at DATETIME NOT NULL,
  end_at   DATETIME NOT NULL,
  mode     ENUM('first','all') NOT NULL DEFAULT 'first' COMMENT 'first = solo alla prima email del mittente',
  created  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (user_id) REFERENCES virtual_users(id) ON DELETE CASCADE
) ENGINE=InnoDB;
CREATE TABLE IF NOT EXISTS autoreply_rules (
  id         INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  period_id  INT UNSIGNED NOT NULL,
  match_type ENUM('address','domain','tld','all') NOT NULL,
  pattern    VARCHAR(255) NOT NULL DEFAULT '',
  subject    VARCHAR(255) NOT NULL DEFAULT '',
  body       TEXT NOT NULL,
  FOREIGN KEY (period_id) REFERENCES autoreply_periods(id) ON DELETE CASCADE
) ENGINE=InnoDB;
SQL

# Utente in sola lettura per Postfix e Dovecot (password generata una volta sola)
secrets=/root/.server-setup-secrets
MAIL_DB_PASS="$(sed -n 's/^MAIL_DB_PASSWORD=//p' "$secrets" 2>/dev/null || true)"
if [[ -z "$MAIL_DB_PASS" ]]; then
  MAIL_DB_PASS="$(random_password 24)"
  save_secret MAIL_DB_PASSWORD "$MAIL_DB_PASS"
fi
for h in localhost 127.0.0.1; do
  mariadb -e "CREATE USER IF NOT EXISTS '$MAIL_DB_USER'@'$h' IDENTIFIED BY '$MAIL_DB_PASS';
              ALTER USER '$MAIL_DB_USER'@'$h' IDENTIFIED BY '$MAIL_DB_PASS';
              GRANT SELECT ON \`$MAIL_DB_NAME\`.* TO '$MAIL_DB_USER'@'$h';"
done
mariadb -e "FLUSH PRIVILEGES;"
ok "Database pronto (utente in sola lettura: $MAIL_DB_USER)"

# -----------------------------------------------------------------------------
step "3/9 Utente vmail e caselle"
# -----------------------------------------------------------------------------
if ! getent group vmail >/dev/null; then groupadd --system --gid "$VMAIL_UID" vmail 2>/dev/null || groupadd --system vmail; fi
if ! id vmail &>/dev/null; then
  useradd --system --uid "$VMAIL_UID" --gid vmail --home-dir "$VMAIL_DIR" \
          --no-create-home --shell /usr/sbin/nologin vmail 2>/dev/null \
  || useradd --system --gid vmail --home-dir "$VMAIL_DIR" --no-create-home --shell /usr/sbin/nologin vmail
fi
VMAIL_UID="$(id -u vmail)"; VMAIL_GID="$(getent group vmail | cut -d: -f3)"
install -d -m 770 -o vmail -g vmail "$VMAIL_DIR"
ok "Caselle in $VMAIL_DIR (uid $VMAIL_UID)"

# -----------------------------------------------------------------------------
step "4/9 Certificato TLS"
# -----------------------------------------------------------------------------
CERT="/etc/ssl/certs/ssl-cert-snakeoil.pem"
KEY="/etc/ssl/private/ssl-cert-snakeoil.key"
if is_yes "${MAIL_SSL:-yes}"; then
  if [[ ! -f "/etc/letsencrypt/live/$MAIL_HOSTNAME/fullchain.pem" ]]; then
    if request_certificate "$MAIL_HOSTNAME" "$MAIL_HOSTNAME"; then :; else
      warn "Certificato non ottenuto: uso quello autofirmato. Rilancia lo script quando il DNS punta al server."
    fi
  fi
  if [[ -f "/etc/letsencrypt/live/$MAIL_HOSTNAME/fullchain.pem" ]]; then
    CERT="/etc/letsencrypt/live/$MAIL_HOSTNAME/fullchain.pem"
    KEY="/etc/letsencrypt/live/$MAIL_HOSTNAME/privkey.pem"
  fi
fi
ok "Certificato: $CERT"

# -----------------------------------------------------------------------------
step "5/9 Postfix"
# -----------------------------------------------------------------------------
backup_file /etc/postfix/main.cf
backup_file /etc/postfix/master.cf
install -d -m 750 -o root -g postfix "$PF_MYSQL"

pf_map() {   # pf_map <file> <query>
  cat >"$PF_MYSQL/$1" <<CONF
# Generato da 03-mail-server.sh
# 127.0.0.1 (TCP) perché smtpd gira in chroot e non vede il socket di MariaDB
hosts    = 127.0.0.1
user     = $MAIL_DB_USER
password = $MAIL_DB_PASS
dbname   = $MAIL_DB_NAME
query    = $2
CONF
  chown root:postfix "$PF_MYSQL/$1"; chmod 640 "$PF_MYSQL/$1"
}
pf_map virtual-domains.cf   "SELECT 1 FROM virtual_domains WHERE name='%s' AND active=1"
pf_map virtual-mailboxes.cf "SELECT 1 FROM virtual_users u JOIN virtual_domains d ON d.id=u.domain_id WHERE u.email='%s' AND u.active=1 AND d.active=1"
pf_map virtual-aliases.cf   "SELECT a.destination FROM virtual_aliases a JOIN virtual_domains d ON d.id=a.domain_id WHERE a.source='%s' AND a.active=1 AND d.active=1"
pf_map virtual-email2email.cf "SELECT email FROM virtual_users WHERE email='%s' AND active=1"
pf_map sender-login.cf      "SELECT email FROM virtual_users WHERE email='%s' AND active=1 UNION SELECT destination FROM virtual_aliases WHERE source='%s' AND active=1"

postconf -e \
  "myhostname = $MAIL_HOSTNAME" \
  "myorigin = /etc/mailname" \
  "mydestination = localhost" \
  "mynetworks = 127.0.0.0/9 [::1]/128" \
  "inet_interfaces = all" \
  "inet_protocols = $([[ -e /proc/net/if_inet6 ]] && echo all || echo ipv4)" \
  "smtpd_banner = \$myhostname ESMTP" \
  "biff = no" \
  "append_dot_mydomain = no" \
  "message_size_limit = $MSG_LIMIT" \
  "mailbox_size_limit = 0" \
  "recipient_delimiter = +" \
  "virtual_mailbox_domains = mysql:$PF_MYSQL/virtual-domains.cf" \
  "virtual_mailbox_maps = mysql:$PF_MYSQL/virtual-mailboxes.cf" \
  "virtual_alias_maps = mysql:$PF_MYSQL/virtual-aliases.cf, mysql:$PF_MYSQL/virtual-email2email.cf" \
  "virtual_transport = lmtp:unix:private/dovecot-lmtp" \
  "smtpd_sender_login_maps = mysql:$PF_MYSQL/sender-login.cf" \
  "smtpd_tls_cert_file = $CERT" \
  "smtpd_tls_key_file = $KEY" \
  "smtpd_tls_security_level = may" \
  "smtpd_tls_auth_only = yes" \
  "smtpd_tls_mandatory_protocols = >=TLSv1.2" \
  "smtpd_tls_protocols = >=TLSv1.2" \
  "smtp_tls_security_level = may" \
  "smtp_tls_session_cache_database = btree:\${data_directory}/smtp_scache" \
  "smtpd_sasl_type = dovecot" \
  "smtpd_sasl_path = private/auth" \
  "smtpd_sasl_auth_enable = no" \
  "smtpd_helo_required = yes" \
  "disable_vrfy_command = yes" \
  "smtpd_helo_restrictions = permit_mynetworks, reject_invalid_helo_hostname, reject_non_fqdn_helo_hostname" \
  "smtpd_sender_restrictions = permit_mynetworks, reject_non_fqdn_sender, reject_unknown_sender_domain" \
  "smtpd_relay_restrictions = permit_mynetworks, permit_sasl_authenticated, defer_unauth_destination" \
  "smtpd_recipient_restrictions = permit_mynetworks, permit_sasl_authenticated, reject_non_fqdn_recipient, reject_unknown_recipient_domain, reject_unauth_destination, check_policy_service unix:private/quota-status"

# Porte per i client di posta: 587 (STARTTLS) e 465 (TLS implicito)
for svc in submission submissions; do
  postconf -M "$svc/inet=$svc inet n - y - - smtpd"
  postconf -P "$svc/inet/syslog_name=postfix/$svc" \
              "$svc/inet/smtpd_sasl_auth_enable=yes" \
              "$svc/inet/smtpd_tls_auth_only=yes" \
              "$svc/inet/smtpd_client_restrictions=permit_sasl_authenticated,reject" \
              "$svc/inet/smtpd_sender_restrictions=reject_sender_login_mismatch,permit_sasl_authenticated,reject" \
              "$svc/inet/smtpd_relay_restrictions=permit_sasl_authenticated,reject" \
              "$svc/inet/smtpd_recipient_restrictions=permit_sasl_authenticated,reject" \
              "$svc/inet/milter_macro_daemon_name=ORIGINATING"
done
postconf -P "submission/inet/smtpd_tls_security_level=encrypt"
postconf -P "submissions/inet/smtpd_tls_wrappermode=yes"

postfix check || die "Configurazione Postfix non valida"
ok "Postfix configurato"

# -----------------------------------------------------------------------------
step "6/9 Dovecot $DOVECOT_VER"
# -----------------------------------------------------------------------------
backup_file /etc/dovecot/dovecot.conf
protocols="imap lmtp"; is_yes "${MAIL_ENABLE_POP3:-yes}" && protocols="imap pop3 lmtp"
# Senza IPv6 Dovecot non parte se prova ad ascoltare anche su "::"
listen="*, ::"; [[ -e /proc/net/if_inet6 ]] || listen="*"
HOME_SQL="CONCAT('$VMAIL_DIR/', SUBSTRING_INDEX(email,'@',-1), '/', SUBSTRING_INDEX(email,'@',1))"

# Parti comuni a Dovecot 2.3 e 2.4
dovecot_common() {
cat <<CONF
protocols = $protocols
listen = $listen
auth_mechanisms = plain login
mail_uid = vmail
mail_gid = vmail
first_valid_uid = $VMAIL_UID
last_valid_uid = $VMAIL_UID

namespace inbox {
  inbox = yes
  separator = /
  mailbox Drafts {
    special_use = \\Drafts
    auto = subscribe
  }
  mailbox Sent {
    special_use = \\Sent
    auto = subscribe
  }
  mailbox Junk {
    special_use = \\Junk
    auto = subscribe
  }
  mailbox Trash {
    special_use = \\Trash
    auto = subscribe
  }
  mailbox Archive {
    special_use = \\Archive
    auto = create
  }
}

# Quote: LMTP controlla la quota prima di accettare il messaggio e il servizio
# quota-status permette a Postfix di rifiutare in SMTP i messaggi per caselle piene
lmtp_rcpt_check_quota = yes
service quota-status {
  executable = quota-status -p postfix
  unix_listener /var/spool/postfix/private/quota-status {
    mode = 0660
    user = postfix
    group = postfix
  }
  client_limit = 1
}

service lmtp {
  unix_listener /var/spool/postfix/private/dovecot-lmtp {
    mode = 0600
    user = postfix
    group = postfix
  }
}

service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0660
    user = postfix
    group = postfix
  }
  unix_listener auth-userdb {
    mode = 0600
    user = vmail
  }
}
CONF
}

if [[ "$DOVECOT_VER" == 2.3* ]]; then
  # ---------- Dovecot 2.3 (Debian 12) ----------
  cat >/etc/dovecot/dovecot-sql.conf.ext <<CONF
# Generato da 03-mail-server.sh
driver = mysql
connect = host=127.0.0.1 dbname=$MAIL_DB_NAME user=$MAIL_DB_USER password=$MAIL_DB_PASS
default_pass_scheme = SHA512-CRYPT
password_query = SELECT u.email AS user, u.password FROM virtual_users u JOIN virtual_domains d ON d.id=u.domain_id WHERE u.email='%u' AND u.active=1 AND d.active=1 AND FIND_IN_SET('%s', d.protocols) > 0 AND FIND_IN_SET('%s', u.deny_protocols) = 0
user_query = SELECT $VMAIL_UID AS uid, $VMAIL_GID AS gid, $HOME_SQL AS home, CONCAT('*:storage=', quota_mb, 'M') AS quota_rule FROM virtual_users WHERE email='%u' AND active=1
iterate_query = SELECT email AS user FROM virtual_users WHERE active=1
CONF
  chown root:dovecot /etc/dovecot/dovecot-sql.conf.ext; chmod 640 /etc/dovecot/dovecot-sql.conf.ext
  {
    echo "# Generato da 03-mail-server.sh per Dovecot 2.3 - $(date '+%F %T')"
    echo "# L'originale è in $BACKUP_DIR"
    echo "mail_location = maildir:~/Maildir"
    echo "mail_privileged_group = mail"
    echo "disable_plaintext_auth = yes"
    echo "auth_username_format = %Lu"
    echo "ssl = required"
    echo "ssl_cert = <$CERT"
    echo "ssl_key = <$KEY"
    echo "ssl_min_protocol = TLSv1.2"
    echo "ssl_prefer_server_ciphers = yes"
    echo
    echo "# Quote (quota_mb del database; 0 = illimitata)"
    echo "mail_plugins = \$mail_plugins quota"
    echo "protocol imap {"
    echo "  mail_plugins = \$mail_plugins imap_quota"
    echo "}"
    echo "plugin {"
    echo "  quota = count:Casella"
    echo "  quota_vsizes = yes"
    echo "  quota_status_success = DUNNO"
    echo "  quota_status_nouser = DUNNO"
    echo "  quota_status_overquota = \"552 5.2.2 Mailbox is full\""
    echo "}"
    echo
    echo "# Risponditore automatico: script Sieve della casella, scritto da mail-admin.sh"
    echo "protocol lmtp {"
    echo "  mail_plugins = \$mail_plugins sieve"
    echo "}"
    echo "plugin {"
    echo "  sieve = file:~/sieve;active=~/.dovecot.sieve"
    echo "  sieve_extensions = +vacation-seconds"
    echo "  sieve_vacation_min_period = 0"
    echo "  sieve_vacation_max_period = 3650d"
    echo "}"
    echo
    echo "passdb {"
    echo "  driver = sql"
    echo "  args = /etc/dovecot/dovecot-sql.conf.ext"
    echo "}"
    echo "userdb {"
    echo "  driver = sql"
    echo "  args = /etc/dovecot/dovecot-sql.conf.ext"
    echo "}"
    dovecot_common
  } >/etc/dovecot/dovecot.conf
else
  # ---------- Dovecot 2.4 (Debian 13) ----------
  {
    echo "# Generato da 03-mail-server.sh per Dovecot 2.4 - $(date '+%F %T')"
    echo "# L'originale è in $BACKUP_DIR"
    echo "dovecot_config_version = $DOVECOT_VER"
    echo "dovecot_storage_version = $DOVECOT_VER"
    echo
    echo "mail_driver = maildir"
    echo "mail_home = $VMAIL_DIR/%{user | domain}/%{user | username}"
    echo "mail_path = ~/Maildir"
    echo "auth_username_format = %{user | lower}"
    echo
    echo "ssl = required"
    echo "ssl_server_cert_file = $CERT"
    echo "ssl_server_key_file = $KEY"
    echo
    echo "# Quote (quota_mb del database; 0 = illimitata)"
    echo "mail_plugins {"
    echo "  quota = yes"
    echo "}"
    echo "protocol imap {"
    echo "  mail_plugins {"
    echo "    imap_quota = yes"
    echo "  }"
    echo "}"
    echo "mailbox_list_index = yes"
    echo "quota_storage_size = unlimited"
    echo "quota \"Casella\" {"
    echo "}"
    echo "quota_status_success = DUNNO"
    echo "quota_status_nouser = DUNNO"
    echo "quota_status_overquota = \"552 5.2.2 Mailbox is full\""
    echo
    echo "# Risponditore automatico: script Sieve della casella, scritto da mail-admin.sh"
    echo "protocol lmtp {"
    echo "  mail_plugins {"
    echo "    sieve = yes"
    echo "  }"
    echo "}"
    echo "sieve_script personal {"
    echo "  driver = file"
    echo "  path = ~/sieve"
    echo "  active_path = ~/.dovecot.sieve"
    echo "}"
    echo "sieve_extensions {"
    echo "  vacation-seconds = yes"
    echo "}"
    echo "sieve_vacation_min_period = 0"
    echo "sieve_vacation_max_period = 3650d"
    echo
    echo "sql_driver = mysql"
    echo "mysql 127.0.0.1 {"
    echo "  user = $MAIL_DB_USER"
    echo "  password = $MAIL_DB_PASS"
    echo "  dbname = $MAIL_DB_NAME"
    echo "}"
    echo
    echo "passdb sql {"
    echo "  query = SELECT u.email AS user, u.password FROM virtual_users u JOIN virtual_domains d ON d.id=u.domain_id WHERE u.email='%{user}' AND u.active=1 AND d.active=1 AND FIND_IN_SET('%{protocol}', d.protocols) > 0 AND FIND_IN_SET('%{protocol}', u.deny_protocols) = 0"
    echo "}"
    echo "userdb sql {"
    echo "  query = SELECT $VMAIL_UID AS uid, $VMAIL_GID AS gid, $HOME_SQL AS home, IF(quota_mb>0, CONCAT(quota_mb, 'M'), 'unlimited') AS quota_storage_size FROM virtual_users WHERE email='%{user}' AND active=1"
    echo "  iterate_query = SELECT email AS user FROM virtual_users WHERE active=1"
    echo "}"
    echo
    dovecot_common
  } >/etc/dovecot/dovecot.conf
fi
chown root:dovecot /etc/dovecot/dovecot.conf; chmod 640 /etc/dovecot/dovecot.conf
doveconf -n >/dev/null || die "Configurazione Dovecot non valida: controlla 'doveconf -n'"
ok "Dovecot configurato"

# Avvisi di casella quasi piena e piena: controllo ogni 10 minuti
cat >/etc/systemd/system/mail-quota-notify.service <<UNIT
# Generato da 03-mail-server.sh
[Unit]
Description=Avvisi di casella di posta quasi piena o piena
After=mariadb.service dovecot.service

[Service]
Type=oneshot
ExecStart=/bin/bash $BASE/mail-admin.sh quota-notify
UNIT
cat >/etc/systemd/system/mail-quota-notify.timer <<UNIT
# Generato da 03-mail-server.sh
[Unit]
Description=Controllo ogni 10 minuti dello spazio delle caselle di posta

[Timer]
OnCalendar=*:0/10
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now mail-quota-notify.timer >/dev/null 2>&1
ok "Avvisi di casella piena attivi (controllo ogni 10 minuti)"

# -----------------------------------------------------------------------------
step "7/9 DKIM (OpenDKIM)"
# -----------------------------------------------------------------------------
if is_yes "${ENABLE_DKIM:-yes}"; then
  apt_install opendkim opendkim-tools
  install -d -m 750 -o opendkim -g opendkim "$DKIM_DIR" "$DKIM_DIR/keys"
  touch "$DKIM_DIR/key.table" "$DKIM_DIR/signing.table"
  cat >"$DKIM_DIR/trusted.hosts" <<CONF
127.0.0.1
::1
localhost
$MAIL_HOSTNAME
CONF
  backup_file /etc/opendkim.conf
  {
    echo "# Generato da 03-mail-server.sh - $(date '+%F %T')"
    echo "Syslog                yes"
    echo "SyslogSuccess         yes"
    echo "UMask                 007"
    echo "UserID                opendkim"
    echo "PidFile               /run/opendkim/opendkim.pid"
    echo "# TCP perché smtpd di Postfix gira in chroot"
    echo "Socket                inet:8891@127.0.0.1"
    echo "Mode                  sv"
    echo "Canonicalization      relaxed/simple"
    echo "OversignHeaders       From"
    echo "KeyTable              refile:$DKIM_DIR/key.table"
    echo "SigningTable          refile:$DKIM_DIR/signing.table"
    echo "ExternalIgnoreList    $DKIM_DIR/trusted.hosts"
    echo "InternalHosts         $DKIM_DIR/trusted.hosts"
    [[ -f /usr/share/dns/root.key ]] && echo "TrustAnchorFile       /usr/share/dns/root.key"
  } >/etc/opendkim.conf
  # Il file di default Debian può forzare un socket diverso: lo allineo
  [[ -f /etc/default/opendkim ]] && sed -i 's|^SOCKET=.*|SOCKET=inet:8891@127.0.0.1|' /etc/default/opendkim

  # Chiave per ogni dominio già presente nel database
  while read -r d; do
    [[ -n "$d" ]] && dkim_add_domain "$d" && info "DKIM pronto per $d"
  done < <(mariadb -N -B "$MAIL_DB_NAME" -e "SELECT name FROM virtual_domains")
  chown -R opendkim:opendkim "$DKIM_DIR"

  systemctl enable opendkim >/dev/null 2>&1
  systemctl restart opendkim
  postconf -e "milter_default_action = accept" \
              "milter_protocol = 6" \
              "smtpd_milters = inet:127.0.0.1:8891" \
              "non_smtpd_milters = inet:127.0.0.1:8891"
  ok "OpenDKIM attivo (firma in uscita, verifica in entrata)"
else
  postconf -X smtpd_milters non_smtpd_milters 2>/dev/null || true
  info "DKIM disattivato (ENABLE_DKIM=no)"
fi

# -----------------------------------------------------------------------------
step "8/9 Firewall e fail2ban"
# -----------------------------------------------------------------------------
if command -v ufw &>/dev/null && [[ "$(ufw status)" == *"Status: active"* ]]; then
  ports="25 465 587 143 993"; is_yes "${MAIL_ENABLE_POP3:-yes}" && ports="$ports 110 995"
  for p in $ports; do ufw allow "$p/tcp" comment "Mail" >/dev/null; done
  ok "Porte aperte: $ports"
fi
if [[ -d /etc/fail2ban/jail.d ]]; then
  cat >/etc/fail2ban/jail.d/10-mail.local <<CONF
# Generato da 03-mail-server.sh
[postfix]
enabled = true
mode    = aggressive

[dovecot]
enabled = true
CONF
  systemctl restart fail2ban || warn "fail2ban non riavviato"
  ok "fail2ban attivo per Postfix e Dovecot"
fi

systemctl enable postfix dovecot >/dev/null 2>&1
systemctl restart dovecot
systemctl restart postfix

# -----------------------------------------------------------------------------
step "9/9 Riepilogo"
# -----------------------------------------------------------------------------
ip="$(primary_ip)"
cat <<SUM

  Server:  $MAIL_HOSTNAME   (IP ${ip:-?})
  Client:  IMAP $MAIL_HOSTNAME:993 (SSL)  |  POP3 $MAIL_HOSTNAME:995 (SSL)
           SMTP $MAIL_HOSTNAME:587 (STARTTLS) o 465 (SSL)
           nome utente = indirizzo email completo

  Prossimi passi:
    sudo $BASE/mail-admin.sh domain-add esempio.it
    sudo $BASE/mail-admin.sh user-add info@esempio.it

  I record DNS (MX, SPF, DKIM, DMARC) di ogni dominio si vedono con:
    sudo $BASE/mail-admin.sh dns esempio.it

SUM
ok "Script 3 completato. Log: $LOG_FILE"
