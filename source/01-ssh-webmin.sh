#!/usr/bin/env bash
# =============================================================================
# 01-ssh-webmin.sh - Accesso SSH sicuro, firewall, fail2ban e Webmin
# =============================================================================
# Uso:  sudo ./01-ssh-webmin.sh
# Configurazione: config/server.conf (vedi config/server.conf.example)
# =============================================================================

# shellcheck source=lib/common.sh
source "$(dirname "$(readlink -f "$0")")/lib/common.sh"

require_root
require_debian
load_config

SSH_PORT="${SSH_PORT:-22}"
WEBMIN_PORT="${WEBMIN_PORT:-10000}"
SSH_PERMIT_ROOT_LOGIN="${SSH_PERMIT_ROOT_LOGIN:-prohibit-password}"
SSH_PASSWORD_AUTH="${SSH_PASSWORD_AUTH:-yes}"
SSHD_DROPIN="/etc/ssh/sshd_config.d/00-server-setup.conf"

# -----------------------------------------------------------------------------
step "1/7 Sistema di base"
# -----------------------------------------------------------------------------
if [[ -n "${SERVER_HOSTNAME:-}" && "$(hostname -f 2>/dev/null)" != "$SERVER_HOSTNAME" ]]; then
  backup_file /etc/hosts
  hostnamectl set-hostname "$SERVER_HOSTNAME" || warn "Impossibile impostare l'hostname (container?), proseguo"
  short="${SERVER_HOSTNAME%%.*}"
  if grep -qE '^127\.0\.1\.1' /etc/hosts; then
    # riscrittura senza sed -i (funziona anche se /etc/hosts è un bind mount)
    hosts_new="$(sed "s/^127\.0\.1\.1.*/127.0.1.1\t$SERVER_HOSTNAME $short/" /etc/hosts)"
    printf '%s\n' "$hosts_new" >/etc/hosts
  else
    printf '127.0.1.1\t%s %s\n' "$SERVER_HOSTNAME" "$short" >>/etc/hosts
  fi
  ok "Hostname impostato a $SERVER_HOSTNAME"
fi

if [[ -n "${TIMEZONE:-}" ]]; then
  timedatectl set-timezone "$TIMEZONE" && ok "Fuso orario: $TIMEZONE"
fi

apt_update
if is_yes "${UPGRADE_SYSTEM:-yes}"; then
  info "Aggiornamento del sistema (può richiedere qualche minuto)..."
  apt-get full-upgrade -y -qq >/dev/null
  ok "Sistema aggiornato"
fi

apt_install openssh-server sudo curl ca-certificates gnupg apt-transport-https \
            lsb-release unattended-upgrades
# Aggiornamenti di sicurezza automatici
dpkg-reconfigure -f noninteractive unattended-upgrades >/dev/null 2>&1 || true
ok "Pacchetti di base installati"

# -----------------------------------------------------------------------------
step "2/7 Utente amministratore"
# -----------------------------------------------------------------------------
if [[ -n "${ADMIN_USER:-}" ]]; then
  if id "$ADMIN_USER" &>/dev/null; then
    info "L'utente $ADMIN_USER esiste già"
  else
    adduser --disabled-password --gecos "" "$ADMIN_USER" >/dev/null
    pw="$(random_password 20)"
    echo "$ADMIN_USER:$pw" | chpasswd
    save_secret "ADMIN_USER_PASSWORD" "$pw"
    ok "Creato utente $ADMIN_USER (password salvata in /root/.server-setup-secrets)"
  fi
  usermod -aG sudo "$ADMIN_USER"

  if [[ -n "${ADMIN_SSH_PUBKEY:-}" ]]; then
    home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
    install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "$home/.ssh"
    touch "$home/.ssh/authorized_keys"
    grep -qxF "$ADMIN_SSH_PUBKEY" "$home/.ssh/authorized_keys" || echo "$ADMIN_SSH_PUBKEY" >>"$home/.ssh/authorized_keys"
    chown "$ADMIN_USER:$ADMIN_USER" "$home/.ssh/authorized_keys"
    chmod 600 "$home/.ssh/authorized_keys"
    ok "Chiave SSH aggiunta per $ADMIN_USER"
  fi
else
  info "Nessun utente amministratore da creare (ADMIN_USER vuoto)"
fi

# -----------------------------------------------------------------------------
step "3/7 Configurazione SSH"
# -----------------------------------------------------------------------------
# Controllo di sicurezza: senza password serve almeno una chiave autorizzata
if ! is_yes "$SSH_PASSWORD_AUTH"; then
  found_key=0
  while IFS=: read -r _ _ uid _ _ home _; do
    if [[ ( $uid -ge 1000 || $uid -eq 0 ) && -s "$home/.ssh/authorized_keys" ]]; then found_key=1; break; fi
  done </etc/passwd
  if [[ $found_key -eq 0 ]]; then
    warn "Nessuna chiave SSH autorizzata trovata: mantengo l'accesso con password per non chiuderti fuori."
    SSH_PASSWORD_AUTH="yes"
  fi
fi
pw_auth=$(is_yes "$SSH_PASSWORD_AUTH" && echo yes || echo no)

backup_file "$SSHD_DROPIN"
mkdir -p /etc/ssh/sshd_config.d
cat >"$SSHD_DROPIN" <<CONF
# Generato da 01-ssh-webmin.sh - $(date '+%F %T')
# I file in sshd_config.d hanno precedenza su /etc/ssh/sshd_config
Port $SSH_PORT
PermitRootLogin $SSH_PERMIT_ROOT_LOGIN
PasswordAuthentication $pw_auth
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
MaxAuthTries 4
LoginGraceTime 30
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
CONF

# Garantisce che sshd_config includa la directory dei drop-in
if ! grep -qE '^\s*Include\s+/etc/ssh/sshd_config.d/\*\.conf' /etc/ssh/sshd_config; then
  backup_file /etc/ssh/sshd_config
  sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi

install -d -m 755 /run/sshd   # serve a "sshd -t" se il servizio non è mai partito
sshd -t || die "Configurazione SSH non valida, controlla $SSHD_DROPIN"
if systemctl is-enabled ssh.socket &>/dev/null; then
  warn "ssh.socket è attivo: disattivo l'attivazione via socket per usare la porta configurata"
  systemctl disable --now ssh.socket
fi
systemctl enable ssh >/dev/null 2>&1
systemctl restart ssh
ok "SSH attivo sulla porta $SSH_PORT (root: $SSH_PERMIT_ROOT_LOGIN, password: $pw_auth)"

# -----------------------------------------------------------------------------
step "4/7 Firewall (ufw)"
# -----------------------------------------------------------------------------
allow_port() {   # allow_port <porta> <commento>
  local port="$1" comment="$2"
  # Tolgo le regole precedenti con lo stesso commento: rilanciando lo script dopo
  # aver cambiato porta SSH o ADMIN_ALLOWED_IPS non resta aperta la vecchia.
  ufw_del_comment "$comment"
  if [[ -z "${ADMIN_ALLOWED_IPS:-}" ]]; then
    ufw allow "$port/tcp" comment "$comment" >/dev/null
  else
    for src in $ADMIN_ALLOWED_IPS; do
      ufw allow from "$src" to any port "$port" proto tcp comment "$comment" >/dev/null
    done
  fi
}

if is_yes "${ENABLE_FIREWALL:-yes}"; then
  apt_install ufw
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  allow_port "$SSH_PORT" "SSH"
  is_yes "${INSTALL_WEBMIN:-yes}" && allow_port "$WEBMIN_PORT" "Webmin"
  ufw --force enable >/dev/null
  ok "Firewall attivo"
  ufw status numbered
else
  info "Firewall non configurato (ENABLE_FIREWALL=no)"
fi

# -----------------------------------------------------------------------------
step "5/7 Fail2ban"
# -----------------------------------------------------------------------------
if is_yes "${INSTALL_FAIL2BAN:-yes}"; then
  apt_install fail2ban python3-systemd
  if is_yes "${ENABLE_FIREWALL:-yes}"; then banaction="ufw"; else apt_install nftables; banaction="nftables-multiport"; fi
  cat >/etc/fail2ban/jail.d/00-server-setup.local <<CONF
# Generato da 01-ssh-webmin.sh
[DEFAULT]
backend   = systemd
banaction = $banaction
bantime   = 1h
findtime  = 10m
maxretry  = 5

[sshd]
enabled = true
port    = $SSH_PORT
CONF
  systemctl enable fail2ban >/dev/null 2>&1
  systemctl restart fail2ban
  ok "Fail2ban attivo per SSH"
else
  info "Fail2ban non installato (INSTALL_FAIL2BAN=no)"
fi

# -----------------------------------------------------------------------------
step "6/7 Webmin"
# -----------------------------------------------------------------------------
if is_yes "${INSTALL_WEBMIN:-yes}"; then
  if ! is_installed webmin; then
    tmp="$(mktemp -d)"
    curl -fsSL -o "$tmp/webmin-setup-repo.sh" \
      https://raw.githubusercontent.com/webmin/webmin/master/webmin-setup-repo.sh
    sh "$tmp/webmin-setup-repo.sh" --force >/dev/null
    rm -rf "$tmp"
    APT_UPDATED=0; apt_update
    apt-get install -y -qq --install-recommends webmin >/dev/null
    ok "Webmin installato"
  else
    info "Webmin già installato"
  fi

  conf=/etc/webmin/miniserv.conf
  backup_file "$conf"
  sed -i "s/^port=.*/port=$WEBMIN_PORT/; s/^listen=.*/listen=$WEBMIN_PORT/" "$conf"
  if [[ -n "${ADMIN_ALLOWED_IPS:-}" ]]; then
    sed -i '/^allow=/d' "$conf"
    echo "allow=127.0.0.1 $ADMIN_ALLOWED_IPS" >>"$conf"
  fi
  systemctl enable webmin >/dev/null 2>&1
  systemctl restart webmin
  ok "Webmin in ascolto sulla porta $WEBMIN_PORT"
else
  info "Webmin non installato (INSTALL_WEBMIN=no)"
fi

# -----------------------------------------------------------------------------
step "7/7 Riepilogo"
# -----------------------------------------------------------------------------
ip="$(primary_ip)"
cat <<SUM

  SSH:     ssh -p $SSH_PORT ${ADMIN_USER:-root}@${ip:-<ip-server>}
SUM
is_yes "${INSTALL_WEBMIN:-yes}" && echo "  Webmin:  https://${ip:-<ip-server>}:$WEBMIN_PORT  (accesso con root o con un utente del gruppo sudo)"
[[ -f /root/.server-setup-secrets ]] && echo "  Password generate: /root/.server-setup-secrets"
cat <<SUM

  IMPORTANTE: prima di chiudere questa sessione apri un secondo terminale
  e verifica di riuscire ad accedere via SSH con la nuova configurazione.

SUM
ok "Script 1 completato. Log: $LOG_FILE"
