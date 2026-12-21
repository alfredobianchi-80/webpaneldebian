#!/usr/bin/env bash
# =============================================================================
# 05-docker.sh - Docker Engine e Docker Compose
# =============================================================================
# Uso:  sudo ./05-docker.sh
# Installa Docker dal repository ufficiale (download.docker.com) e prepara la
# cartella delle app Compose ($DOCKER_APPS_DIR/<app>/compose.yaml), gestite con:
#   sudo ./docker-admin.sh app-add gitea compose.yaml
#   sudo ./docker-admin.sh app-up gitea
# Per pubblicare un'app su un sito con HTTPS:
#   sudo ./add-site.sh esempio.it git --proxy 3000 --ssl
#
# Attenzione: Docker scrive regole proprie nel firewall e scavalca ufw. Per
# questo, con DOCKER_LOCAL_PORTS_ONLY=yes, le porte dei container vengono
# pubblicate solo su 127.0.0.1 e si espongono all'esterno tramite Apache.
# =============================================================================

BASE="$(dirname "$(readlink -f "$0")")"
# shellcheck source=lib/common.sh
source "$BASE/lib/common.sh"

require_root
require_debian
load_config

APPS_DIR="${DOCKER_APPS_DIR:-/opt/docker-apps}"
LOG_SIZE="${DOCKER_LOG_MAX_SIZE:-10m}"
LOG_FILES="${DOCKER_LOG_MAX_FILES:-3}"
[[ "$APPS_DIR" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "DOCKER_APPS_DIR non valido: $APPS_DIR"
[[ "$LOG_SIZE" =~ ^[0-9]+[kmg]$ ]] || die "DOCKER_LOG_MAX_SIZE non valido (es. 10m): $LOG_SIZE"
[[ "$LOG_FILES" =~ ^[0-9]+$ ]] || die "DOCKER_LOG_MAX_FILES non valido: $LOG_FILES"
case "$(dpkg --print-architecture)" in
  amd64|arm64|armhf|ppc64el|s390x) ;;
  *) die "Architettura non supportata da Docker: $(dpkg --print-architecture)" ;;
esac

# -----------------------------------------------------------------------------
step "1/5 Repository Docker"
# -----------------------------------------------------------------------------
# Pacchetti Debian che vanno in conflitto con quelli ufficiali
old=()
for p in docker.io docker-doc docker-compose podman-docker containerd runc; do
  is_installed "$p" && old+=("$p")
done
if [[ ${#old[@]} -gt 0 ]]; then
  warn "Pacchetti in conflitto installati: ${old[*]}"
  ask_yes_no "Rimuoverli (i container e le immagini in /var/lib/docker restano)?" y \
    || die "Interrotto: rimuovi a mano ${old[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get remove -y "${old[@]}" >/dev/null
  ok "Rimossi: ${old[*]}"
fi

apt_install ca-certificates curl jq
install -d -m 755 /etc/apt/keyrings
if [[ ! -s /etc/apt/keyrings/docker.asc ]]; then
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc \
    || die "Download della chiave Docker non riuscito"
  chmod 644 /etc/apt/keyrings/docker.asc
fi
cat >/etc/apt/sources.list.d/docker.sources <<EOF
# Generato da 05-docker.sh
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: $DEBIAN_CODENAME
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
APT_UPDATED=0; apt_update   # rilegge gli indici con il nuovo repository
ok "Repository download.docker.com ($DEBIAN_CODENAME)"

# -----------------------------------------------------------------------------
step "2/5 Pacchetti"
# -----------------------------------------------------------------------------
apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
ok "$(docker --version), Compose $(docker compose version --short)"

# -----------------------------------------------------------------------------
step "3/5 Configurazione del demone"
# -----------------------------------------------------------------------------
# Log con rotazione (altrimenti crescono senza limiti) e, se richiesto, porte
# pubblicate solo su 127.0.0.1: "ip" vale per la rete predefinita,
# "default-network-opts" per le reti create da Compose. Le altre impostazioni
# esistenti restano.
DJ=/etc/docker/daemon.json
install -d -m 755 /etc/docker
want="$(jq -n --arg s "$LOG_SIZE" --arg f "$LOG_FILES" --arg local "${DOCKER_LOCAL_PORTS_ONLY:-yes}" '
  {"log-driver":"local","log-opts":{"max-size":$s,"max-file":$f},"live-restore":true}
  + (if ($local|test("^(yes|y|si|s|true|1)$";"i")) then {"ip":"127.0.0.1",
      "default-network-opts":{"bridge":{"com.docker.network.bridge.host_binding_ipv4":"127.0.0.1"}}} else {} end)')"
if [[ -s "$DJ" ]]; then
  jq empty "$DJ" 2>/dev/null || die "$DJ non è JSON valido: correggilo prima di continuare"
  backup_file "$DJ"
  new="$(jq -s '.[0] * .[1]' "$DJ" <(echo "$want"))"
  is_yes "${DOCKER_LOCAL_PORTS_ONLY:-yes}" \
    || new="$(jq 'del(.ip) | del(."default-network-opts".bridge."com.docker.network.bridge.host_binding_ipv4")' <<<"$new")"
else
  new="$want"
fi
echo "$new" >"$DJ"
systemctl enable docker >/dev/null 2>&1
systemctl restart docker || die "Docker non si avvia: journalctl -u docker"
ok "Log dei container: max $LOG_FILES file da $LOG_SIZE"
if is_yes "${DOCKER_LOCAL_PORTS_ONLY:-yes}"; then
  ok "Porte dei container pubblicate solo su 127.0.0.1"
else
  warn "Porte dei container pubblicate su tutti gli indirizzi: Docker scavalca ufw"
fi

install -d -m 750 -o root -g root "$APPS_DIR"
ok "Cartella delle app: $APPS_DIR"

for u in ${DOCKER_USERS:-}; do
  if id "$u" &>/dev/null; then
    usermod -aG docker "$u"
    warn "$u aggiunto al gruppo docker: equivale ad accesso root"
  else
    warn "Utente $u inesistente: non aggiunto al gruppo docker"
  fi
done

# -----------------------------------------------------------------------------
step "4/5 Verifica"
# -----------------------------------------------------------------------------
if docker run --rm hello-world >/dev/null 2>&1; then
  docker rmi hello-world >/dev/null 2>&1 || true
  ok "Container di prova eseguito"
else
  warn "Container di prova non eseguito: verifica l'accesso a Docker Hub (registry-1.docker.io)"
fi

# Pannello già installato: lo aggiorno, così compare la sezione Docker
if [[ -f /etc/systemd/system/server-panel.service ]]; then
  if bash "$BASE/panel/install-panel.sh" >/dev/null; then
    ok "Pannello aggiornato con la sezione Docker"
  else
    warn "Aggiornamento del pannello non riuscito: rilancia panel/install-panel.sh"
  fi
fi

# -----------------------------------------------------------------------------
step "5/5 Riepilogo"
# -----------------------------------------------------------------------------
cat <<SUM

  Docker:   $(docker version --format '{{.Server.Version}}' 2>/dev/null), Compose $(docker compose version --short)
  App:      $APPS_DIR/<app>/compose.yaml

  Creare e avviare un'app:
    sudo $BASE/docker-admin.sh app-add nome compose.yaml
    sudo $BASE/docker-admin.sh app-up nome
  Pubblicarla su un sito (porta locale dell'app, es. 8080):
    sudo $BASE/add-site.sh esempio.it app --proxy 8080 --ssl

SUM
ok "Script 5 completato. Log: $LOG_FILE"
