#!/usr/bin/env bash
# =============================================================================
# 04-ftp-server.sh - Server FTPS (Pure-FTPd) con account su MariaDB
# =============================================================================
# Uso:  sudo ./04-ftp-server.sh   (si può rilanciare: aggiorna anche gli account)
# Due tipi di account (vedi ftp-admin.sh):
#   - legati a un sito: scrivono con l'utente del dominio, quindi i file
#     caricati sono subito leggibili da Apache e da PHP;
#   - liberi: uno o più percorsi, ognuno in sola lettura o in lettura e
#     modifica, con scadenza facoltativa.
# Ogni account vede solo la sua cartella $FTP_ACCOUNTS_ROOT/<utente>, dove i
# percorsi permessi sono montati con "mount --bind" (in sola lettura quando
# richiesto). Con FTP_SFTP="yes" gli account possono entrare anche via SFTP
# con una chiave pubblica dedicata.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"
# shellcheck source=lib/web.sh
source "$BASE/lib/web.sh"

require_root
require_debian
load_config

FTP_HOSTNAME="${FTP_HOSTNAME:-$(hostname -f)}"
FTP_DB_NAME="${FTP_DB_NAME:-ftpserver}"
FTP_DB_USER="${FTP_DB_USER:-ftpuser}"
FTP_TLS_LEVEL="${FTP_TLS_LEVEL:-3}"
FTP_ACCOUNTS_ROOT="${FTP_ACCOUNTS_ROOT:-/srv/ftp-accounts}"
FTP_DATA_ROOT="${FTP_DATA_ROOT:-/srv/ftp}"
read -r PASV_FROM PASV_TO <<<"${FTP_PASSIVE_PORTS:-30000 30100}"
CONF=/etc/pure-ftpd/conf
PEM=/etc/ssl/private/pure-ftpd.pem
valid_domain "$FTP_HOSTNAME" || die "FTP_HOSTNAME non valido: $FTP_HOSTNAME"
[[ "$FTP_TLS_LEVEL" =~ ^[123]$ ]] || die "FTP_TLS_LEVEL deve essere 1, 2 o 3"
[[ "$PASV_FROM" =~ ^[0-9]+$ && "$PASV_TO" =~ ^[0-9]+$ && $PASV_FROM -lt $PASV_TO ]] \
  || die "FTP_PASSIVE_PORTS non valido: ${FTP_PASSIVE_PORTS:-}"
for d in "$FTP_ACCOUNTS_ROOT" "$FTP_DATA_ROOT"; do
  [[ "$d" =~ ^/[A-Za-z0-9._/-]+$ && "$d" != */ ]] || die "Percorso non valido: $d"
done
for d in "$FTP_DATA_ROOT" ${FTP_FREE_ROOTS:-${WEB_ROOT:-/home/web}}; do
  case "$FTP_ACCOUNTS_ROOT/" in
    "$d"/*) die "FTP_ACCOUNTS_ROOT ($FTP_ACCOUNTS_ROOT) non può stare dentro $d" ;;
  esac
done

# -----------------------------------------------------------------------------
step "1/8 Pacchetti"
# -----------------------------------------------------------------------------
is_installed mariadb-server || apt_install mariadb-server mariadb-client
systemctl enable --now mariadb >/dev/null 2>&1
apt_install pure-ftpd-mysql openssl acl
ok "Pure-FTPd installato"

# -----------------------------------------------------------------------------
step "2/8 Database $FTP_DB_NAME"
# -----------------------------------------------------------------------------
mariadb <<SQL
CREATE DATABASE IF NOT EXISTS \`$FTP_DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE \`$FTP_DB_NAME\`;
CREATE TABLE IF NOT EXISTS ftp_users (
  id        INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  username  VARCHAR(32)  NOT NULL UNIQUE,
  password  VARCHAR(255) NOT NULL,
  site      VARCHAR(255) NOT NULL COMMENT 'host.dominio del sito',
  dir       VARCHAR(255) NOT NULL,
  uid       INT UNSIGNED NOT NULL,
  gid       INT UNSIGNED NOT NULL,
  active    TINYINT(1)   NOT NULL DEFAULT 1,
  created   DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY site (site)
) ENGINE=InnoDB;
-- Colonne aggiunte con gli account liberi (aggiorna anche i database esistenti)
ALTER TABLE ftp_users
  ADD COLUMN IF NOT EXISTS kind         ENUM('site','free') NOT NULL DEFAULT 'site' AFTER password,
  ADD COLUMN IF NOT EXISTS access       VARCHAR(20) NOT NULL DEFAULT 'full' COMMENT 'solo account di sito' AFTER site,
  ADD COLUMN IF NOT EXISTS expires      DATETIME NULL COMMENT 'NULL = nessuna scadenza' AFTER active,
  ADD COLUMN IF NOT EXISTS delete_after INT NOT NULL DEFAULT -1 COMMENT 'minuti dopo la scadenza: -1 mai, 0 subito' AFTER expires,
  ADD COLUMN IF NOT EXISTS expired      TINYINT(1) NOT NULL DEFAULT 0 AFTER delete_after,
  ADD COLUMN IF NOT EXISTS sftp_key     TEXT NULL COMMENT 'chiave pubblica SSH' AFTER expired,
  ADD COLUMN IF NOT EXISTS created_by   VARCHAR(64) NOT NULL DEFAULT '' COMMENT 'utente del pannello, account temporanei' AFTER created;
CREATE TABLE IF NOT EXISTS ftp_paths (
  id        INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  username  VARCHAR(32)  NOT NULL,
  name      VARCHAR(64)  NOT NULL COMMENT 'sottocartella vista dall utente',
  path      VARCHAR(1024) NOT NULL,
  mode      ENUM('ro','rw') NOT NULL DEFAULT 'rw',
  UNIQUE KEY user_name (username, name),
  KEY username (username)
) ENGINE=InnoDB;
SQL
FTP_DB_PASS="$(sed -n 's/^FTP_DB_PASSWORD=//p' /root/.server-setup-secrets 2>/dev/null || true)"
if [[ -z "$FTP_DB_PASS" ]]; then
  FTP_DB_PASS="$(random_password 24)"
  save_secret FTP_DB_PASSWORD "$FTP_DB_PASS"
fi
mariadb -e "CREATE USER IF NOT EXISTS '$FTP_DB_USER'@'localhost' IDENTIFIED BY '$FTP_DB_PASS';
            ALTER USER '$FTP_DB_USER'@'localhost' IDENTIFIED BY '$FTP_DB_PASS';
            GRANT SELECT ON \`$FTP_DB_NAME\`.* TO '$FTP_DB_USER'@'localhost';
            FLUSH PRIVILEGES;"
ok "Database pronto (utente in sola lettura: $FTP_DB_USER)"

# -----------------------------------------------------------------------------
step "3/8 Certificato TLS"
# -----------------------------------------------------------------------------
build_pem() {   # build_pem <chiave> <certificato>
  umask 077
  cat "$1" "$2" >"$PEM.tmp" && mv "$PEM.tmp" "$PEM"
  chmod 600 "$PEM"
}
LE_DIR="/etc/letsencrypt/live/$FTP_HOSTNAME"
if is_yes "${FTP_SSL:-yes}" && [[ ! -f "$LE_DIR/fullchain.pem" ]]; then
  request_certificate "$FTP_HOSTNAME" "$FTP_HOSTNAME" \
    || warn "Certificato non ottenuto: uso quello autofirmato. Rilancia quando il DNS punta al server."
fi
if [[ -f "$LE_DIR/fullchain.pem" ]]; then
  build_pem "$LE_DIR/privkey.pem" "$LE_DIR/fullchain.pem"
  # Al rinnovo il file per Pure-FTPd va ricostruito
  install -d /etc/letsencrypt/renewal-hooks/deploy
  cat >/etc/letsencrypt/renewal-hooks/deploy/pure-ftpd.sh <<HOOK
#!/bin/sh
# Generato da 04-ftp-server.sh
[ "\$RENEWED_LINEAGE" = "$LE_DIR" ] || exit 0
umask 077
cat "$LE_DIR/privkey.pem" "$LE_DIR/fullchain.pem" > "$PEM"
systemctl restart pure-ftpd-mysql
HOOK
  chmod 755 /etc/letsencrypt/renewal-hooks/deploy/pure-ftpd.sh
  ok "Certificato Let's Encrypt per $FTP_HOSTNAME"
elif [[ ! -f "$PEM" ]]; then
  tmp="$(mktemp -d)"
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -subj "/CN=$FTP_HOSTNAME" \
    -addext "subjectAltName=DNS:$FTP_HOSTNAME" 2>/dev/null
  build_pem "$tmp/key.pem" "$tmp/cert.pem"
  rm -rf "$tmp"
  ok "Certificato autofirmato per $FTP_HOSTNAME"
else
  info "Certificato già presente in $PEM"
fi

# -----------------------------------------------------------------------------
step "4/8 Configurazione Pure-FTPd"
# -----------------------------------------------------------------------------
backup_file /etc/pure-ftpd/db/mysql.conf
cat >/etc/pure-ftpd/db/mysql.conf <<CONFIG
# Generato da 04-ftp-server.sh
MYSQLSocket      /run/mysqld/mysqld.sock
MYSQLUser        $FTP_DB_USER
MYSQLPassword    $FTP_DB_PASS
MYSQLDatabase    $FTP_DB_NAME
MYSQLCrypt       crypt
MYSQLGetPW       SELECT password FROM ftp_users WHERE username="\L" AND active=1 AND (expires IS NULL OR expires>NOW())
MYSQLGetUID      SELECT uid FROM ftp_users WHERE username="\L" AND active=1 AND (expires IS NULL OR expires>NOW())
MYSQLGetGID      SELECT gid FROM ftp_users WHERE username="\L" AND active=1 AND (expires IS NULL OR expires>NOW())
MYSQLGetDir      SELECT dir FROM ftp_users WHERE username="\L" AND active=1 AND (expires IS NULL OR expires>NOW())
CONFIG
chmod 600 /etc/pure-ftpd/db/mysql.conf

# Nel pacchetto Debian ogni file in conf/ è un'opzione
setopt() { echo "$2" >"$CONF/$1"; }
setopt MySQLConfigFile   /etc/pure-ftpd/db/mysql.conf
setopt UnixAuthentication no
setopt PAMAuthentication  no
rm -f "$CONF/PureDB"
setopt ChrootEveryone    yes
setopt NoAnonymous       yes
setopt MinUID            100
setopt DontResolve       yes
setopt Umask             "137 027"
setopt TLS               "$FTP_TLS_LEVEL"
setopt PassivePortRange  "$PASV_FROM $PASV_TO"
setopt MaxClientsNumber  "${FTP_MAX_CLIENTS:-50}"
setopt MaxClientsPerIP   "${FTP_MAX_PER_IP:-8}"
# Il certificato è letto dal percorso fisso $PEM (nessuna opzione nel wrapper Debian)
rm -f "$CONF/CertFile" "$CONF/NoChmod" "$CONF/ProhibitDotFilesWrite"
if [[ -n "${FTP_PASSIVE_IP:-}" ]]; then setopt ForcePassiveIP "$FTP_PASSIVE_IP"; else rm -f "$CONF/ForcePassiveIP"; fi

# Solo autenticazione MySQL
rm -f /etc/pure-ftpd/auth/65unix /etc/pure-ftpd/auth/70pam /etc/pure-ftpd/auth/50pure
ln -sf ../conf/MySQLConfigFile /etc/pure-ftpd/auth/30mysql

systemctl enable pure-ftpd-mysql >/dev/null 2>&1
systemctl restart pure-ftpd-mysql
systemctl is-active --quiet pure-ftpd-mysql || die "Pure-FTPd non è partito: journalctl -u pure-ftpd-mysql"
ok "Pure-FTPd attivo (TLS livello $FTP_TLS_LEVEL, porte passive $PASV_FROM-$PASV_TO)"

# -----------------------------------------------------------------------------
step "5/8 Cartelle degli account, mount all'avvio e scadenze"
# -----------------------------------------------------------------------------
getent group ftp-users >/dev/null || groupadd -r ftp-users
getent group sftp-keys >/dev/null || groupadd -r sftp-keys
install -d -m 755 -o root -g root "$FTP_ACCOUNTS_ROOT" "$FTP_DATA_ROOT"

# I mount bind non sopravvivono al riavvio: li ricrea questo servizio
cat >/etc/systemd/system/ftp-mounts.service <<UNIT
# Generato da 04-ftp-server.sh
[Unit]
Description=Cartelle degli account FTP/SFTP (mount bind)
After=local-fs.target mariadb.service
Wants=mariadb.service
Before=pure-ftpd-mysql.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash $BASE/ftp-admin.sh mount-all

[Install]
WantedBy=multi-user.target
UNIT
# Ogni minuto: disattiva gli account scaduti ed elimina quelli da eliminare
cat >/etc/systemd/system/ftp-expire.service <<UNIT
# Generato da 04-ftp-server.sh
[Unit]
Description=Scadenza degli account FTP/SFTP
After=mariadb.service ftp-mounts.service

[Service]
Type=oneshot
ExecStart=/bin/bash $BASE/ftp-admin.sh expire
UNIT
cat >/etc/systemd/system/ftp-expire.timer <<UNIT
# Generato da 04-ftp-server.sh
[Unit]
Description=Controllo ogni minuto delle scadenze degli account FTP/SFTP

[Timer]
OnCalendar=*-*-* *:*:00
AccuracySec=5s
Persistent=true

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable ftp-mounts.service >/dev/null 2>&1
systemctl enable --now ftp-expire.timer >/dev/null 2>&1
# Aggiorna gli account esistenti (anche quelli creati con la versione precedente)
bash "$BASE/ftp-admin.sh" rebuild
systemctl start ftp-mounts.service 2>/dev/null || true
ok "Cartelle degli account in $FTP_ACCOUNTS_ROOT, dati degli account liberi in $FTP_DATA_ROOT"

# -----------------------------------------------------------------------------
step "6/8 SFTP con chiave pubblica"
# -----------------------------------------------------------------------------
SFTP_CONF=/etc/ssh/sshd_config.d/50-ftp-sftp.conf
if is_yes "${FTP_SFTP:-no}"; then
  is_installed openssh-server || die "FTP_SFTP=yes richiede OpenSSH (script 01)"
  install -d -m 755 /etc/ssh/ftp-keys
  backup_file "$SFTP_CONF"
  # Solo per gli utenti del gruppo sftp-keys (gli account FTP): chroot nella
  # cartella dell'account, solo SFTP, solo chiave. Le chiavi sono in
  # /etc/ssh/ftp-keys/<utente> e ci sono solo finché l'account è utilizzabile.
  cat >"$SFTP_CONF" <<CONFIG
# Generato da 04-ftp-server.sh
Match Group sftp-keys
    ChrootDirectory $FTP_ACCOUNTS_ROOT/%u
    ForceCommand internal-sftp -u 0027
    AuthorizedKeysFile /etc/ssh/ftp-keys/%u
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AllowTcpForwarding no
    AllowAgentForwarding no
    AllowStreamLocalForwarding no
    PermitTunnel no
    X11Forwarding no
    PermitTTY no
CONFIG
  install -d /run/sshd
  if sshd -t; then
    systemctl reload ssh 2>/dev/null || systemctl restart ssh
    ok "SFTP attivo sulla porta SSH ${SSH_PORT:-22} per gli account FTP con chiave"
  else
    rm -f "$SFTP_CONF"
    die "Configurazione SSH non valida: SFTP non attivato"
  fi
  [[ -n "${ADMIN_ALLOWED_IPS:-}" ]] && warn "SSH è aperto solo a ADMIN_ALLOWED_IPS: gli utenti SFTP devono collegarsi da quegli indirizzi"
elif [[ -f "$SFTP_CONF" ]]; then
  rm -f "$SFTP_CONF"
  install -d /run/sshd
  sshd -t && { systemctl reload ssh 2>/dev/null || true; }
  ok "SFTP disattivato (FTP_SFTP=no)"
else
  info "SFTP non attivo (FTP_SFTP=no)"
fi

# -----------------------------------------------------------------------------
step "7/8 Firewall e fail2ban"
# -----------------------------------------------------------------------------
if command -v ufw &>/dev/null && [[ "$(ufw status)" == *"Status: active"* ]]; then
  ufw allow 21/tcp comment "FTP" >/dev/null
  ufw allow "$PASV_FROM:$PASV_TO/tcp" comment "FTP passivo" >/dev/null
  ok "Porte aperte: 21 e $PASV_FROM-$PASV_TO"
fi
if [[ -d /etc/fail2ban/jail.d ]]; then
  cat >/etc/fail2ban/jail.d/20-ftp.local <<CONFIG
# Generato da 04-ftp-server.sh
[pure-ftpd]
enabled = true
CONFIG
  systemctl restart fail2ban || warn "fail2ban non riavviato"
  ok "fail2ban attivo per Pure-FTPd"
fi

# Pannello già installato: lo aggiorno, così compare la sezione FTP
if [[ -f /etc/systemd/system/server-panel.service ]]; then
  if bash "$BASE/panel/install-panel.sh" >/dev/null; then
    ok "Pannello aggiornato con la sezione FTP"
  else
    warn "Aggiornamento del pannello non riuscito: rilancia panel/install-panel.sh"
  fi
fi

# -----------------------------------------------------------------------------
step "8/8 Riepilogo"
# -----------------------------------------------------------------------------
cat <<SUM

  Server:    $FTP_HOSTNAME, porta 21, "FTP esplicito su TLS" (FTPS)
  Passivo:   porte $PASV_FROM-$PASV_TO${FTP_PASSIVE_IP:+, IP $FTP_PASSIVE_IP}

  SFTP:      $(is_yes "${FTP_SFTP:-no}" && echo "attivo sulla porta ${SSH_PORT:-22}, solo con chiave pubblica" || echo "non attivo (FTP_SFTP=no)")

  Account per un sito:
    sudo $BASE/ftp-admin.sh user-add mario www.esempio.it                  (tutto il sito)
    sudo $BASE/ftp-admin.sh user-add grafico www.esempio.it httpdocs-logs  (httpdocs + logs in lettura)
  Account libero con scadenza:
    sudo $BASE/ftp-admin.sh free-add ospite --ro /srv/ftp/listini --rw /srv/ftp/ospite --create \\
         --expires "2027-01-31 18:00" --delete-after 1440

SUM
ok "Script 4 completato. Log: $LOG_FILE"
